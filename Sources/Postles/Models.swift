import Foundation
import UIKit

public struct Config {
    let apiKey: String
    let urlEndpoint: String
    let inAppDelegate: InAppDelegate?
    var inAppCacheMaxAge: TimeInterval = Postles.defaultInAppCacheMaxAge
    var allowedSchemes: [String] = []
}

public class NetworkError: Error { }

public struct Identity: Encodable {
    let anonymousId: String
    let externalId: String?
    let phone: String?
    let email: String?
    let traits: [String: Any]

    enum CodingKeys: String, CodingKey {
        case anonymousId, externalId, phone, email
        case traits = "data"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(anonymousId, forKey: .anonymousId)
        try container.encodeIfPresent(externalId, forKey: .externalId)
        try container.encodeIfPresent(phone, forKey: .phone)
        try container.encodeIfPresent(email, forKey: .email)
        try container.encodeIfPresent(traits, forKey: .traits)
    }
}

struct Alias: Encodable {
    let anonymousId: String
    let externalId: String?
}

public struct Geo: Encodable {
    /// Two-letter ISO country code.
    public let country: String?
    /// Region or state code within the country.
    public let region: String?
    public let city: String?

    public init(country: String? = nil, region: String? = nil, city: String? = nil) {
        self.country = country
        self.region = region
        self.city = city
    }
}

public enum EventLocation {
    case location(Geo)
    case noLocation
}

struct Event: Encodable {
    let name: String
    let anonymousId: String
    let externalId: String?
    let data: [String: Any]
    let geo: EventLocation?

    enum CodingKeys: String, CodingKey {
        case name, anonymousId, externalId, data, geo
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(anonymousId, forKey: .anonymousId)
        try container.encodeIfPresent(externalId, forKey: .externalId)
        try container.encodeIfPresent(data, forKey: .data)
        switch geo {
        case .location(let location): try container.encode(location, forKey: .geo)
        case .noLocation: try container.encodeNil(forKey: .geo)
        case nil: break
        }
    }
}

struct Device: Codable {
    let anonymousId: String
    let externalId: String?
    let deviceId: String
    let token: String?
    let os: String
    let osVersion: String
    let model: String
    let appBuild: String
    let appVersion: String

    init(anonymousId: String, deviceId: String, externalId: String?, token: String?) {
        self.anonymousId = anonymousId
        self.deviceId = deviceId
        self.externalId = externalId
        self.token = token
        self.os = "iOS"
        self.osVersion = UIDevice.current.systemVersion
        self.model = Self.model
        self.appBuild = Self.appBuild
        self.appVersion = Self.appVersion
    }

    static let model: String = {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machineMirror = Mirror(reflecting: systemInfo.machine)
        let identifier = machineMirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(value)))
        }
        return identifier
    }()

    static let appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""

    static let appBuild: String = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
}

public struct Page<T: Decodable>: Decodable {
    public let results: [T]
    public let nextCursor: String?
}

public enum TopicState: String, Codable {
    case subscribed
    case unsubscribed
    case notOptedIn = "not_opted_in"
}

public enum TopicKind: String, Codable {
    case channel
    case topic
}

public struct Topic: Decodable {
    public let subscriptionId: Int
    public let name: String
    public let channel: String
    public let kind: TopicKind
    public let isOptIn: Bool
    public let state: TopicState

    enum CodingKeys: String, CodingKey {
        case subscriptionId, name, channel, kind, isOptIn, state
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.subscriptionId = try container.decode(Int.self, forKey: .subscriptionId)
        self.name = try container.decode(String.self, forKey: .name)
        self.channel = try container.decode(String.self, forKey: .channel)
        self.kind = try container.decodeIfPresent(TopicKind.self, forKey: .kind) ?? .topic
        self.isOptIn = try container.decodeIfPresent(Bool.self, forKey: .isOptIn) ?? false
        self.state = try container.decode(TopicState.self, forKey: .state)
    }
}

public struct TopicChannel: Decodable {
    public let channel: String
    public let label: String
    public let master: Topic?
    public let topics: [Topic]
    public let paused: Bool
    public let canResubscribe: Bool
    public let resubscribeTextNumber: String?
}

struct TopicChannelList: Decodable {
    let channels: [TopicChannel]
}

public struct TopicUpdate: Encodable {
    public let subscriptionId: Int
    public let state: TopicState

    public init(subscriptionId: Int, state: TopicState) {
        self.subscriptionId = subscriptionId
        self.state = state == .subscribed ? .subscribed : .unsubscribed
    }
}

struct TopicStateUpdate: Encodable {
    let anonymousId: String
    let externalId: String?
    let state: TopicState

    init(anonymousId: String, externalId: String?, state: TopicState) {
        self.anonymousId = anonymousId
        self.externalId = externalId
        self.state = state == .subscribed ? .subscribed : .unsubscribed
    }
}

public enum PostlesError: Error, LocalizedError {
    case resubscribeLocked(message: String)

    public var errorDescription: String? {
        switch self {
        case .resubscribeLocked(let message): return message
        }
    }
}

struct ErrorResponse: Decodable {
    let status: String?
    let error: String?
    let code: Int?
}

@available(*, deprecated, message: "Renamed to TopicState. A topic the user has never chosen is reported here as .unsubscribed rather than .notOptedIn.", renamed: "TopicState")
public enum SubscriptionState: String, Codable {
    case subscribed
    case unsubscribed

    var topicState: TopicState {
        self == .subscribed ? .subscribed : .unsubscribed
    }
}

@available(*, deprecated, renamed: "Topic")
public struct SubscriptionPreference: Decodable {
    public let subscriptionId: Int
    public let name: String
    public let channel: String
    public let state: SubscriptionState

    init(topic: Topic) {
        self.subscriptionId = topic.subscriptionId
        self.name = topic.name
        self.channel = topic.channel
        self.state = topic.state == .subscribed ? .subscribed : .unsubscribed
    }
}

public enum NotificationType: String, Decodable {
    case banner
    case alert
    case html
}

public protocol NotificationContent {
    var title: String { get }
    var body: String  { get }
    var readOnShow: Bool? { get }
    var custom: [String: String]? { get }
    var context: [String: String]? { get }
    var screens: [String] { get }
}

extension NotificationContent {
    public var screens: [String] { [] }

    func isShown(on screen: String) -> Bool {
        let name = screen.normalizedScreenName
        return screens.contains { $0.normalizedScreenName == name }
    }
}

extension String {
    var normalizedScreenName: String {
        trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

public struct BannerNotification: NotificationContent, Decodable {
    public let title: String
    public let body: String
    public let readOnShow: Bool?
    public let custom: [String: String]?
    public let context: [String: String]?
    public let screens: [String]

    enum CodingKeys: CodingKey {
        case title
        case body
        case readOnShow
        case custom
        case context
        case screens
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.body = try container.decode(String.self, forKey: .body)
        self.readOnShow = try container.decodeIfPresent(Bool.self, forKey: .readOnShow)
        self.custom = try container.decodeIfPresent([String: String].self, forKey: .custom)
        self.context = try container.decodeIfPresent([String: String].self, forKey: .context)
        self.screens = try container.decodeIfPresent([String].self, forKey: .screens) ?? []
    }
}

public struct AlertNotification: NotificationContent, Decodable {
    public let title: String
    public let body: String
    public let image: String?
    public let readOnShow: Bool?
    public let custom: [String: String]?
    public let context: [String: String]?
    public let screens: [String]

    enum CodingKeys: CodingKey {
        case title
        case body
        case image
        case readOnShow
        case custom
        case context
        case screens
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.body = try container.decode(String.self, forKey: .body)
        self.image = try container.decodeIfPresent(String.self, forKey: .image)
        self.readOnShow = try container.decodeIfPresent(Bool.self, forKey: .readOnShow)
        self.custom = try container.decodeIfPresent([String: String].self, forKey: .custom)
        self.context = try container.decodeIfPresent([String: String].self, forKey: .context)
        self.screens = try container.decodeIfPresent([String].self, forKey: .screens) ?? []
    }
}

public struct HtmlNotification: NotificationContent, Decodable {
    public let title: String
    public let body: String
    public let html: String
    public let readOnShow: Bool?
    public let custom: [String: String]?
    public let context: [String: String]?
    public let screens: [String]

    enum CodingKeys: CodingKey {
        case title
        case body
        case html
        case readOnShow
        case custom
        case screens
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.body = try container.decode(String.self, forKey: .body)
        self.html = try container.decode(String.self, forKey: .html)
        self.readOnShow = try container.decodeIfPresent(Bool.self, forKey: .readOnShow)
        self.screens = try container.decodeIfPresent([String].self, forKey: .screens) ?? []

        let customProperties = try container.decodeIfPresent([String: Any].self, forKey: .custom)
        let contextProperties = customProperties?["context"] as? [String: Any]

        let context = contextProperties?.reduce(into: [String: String]()) { dict, tuple in
            dict[tuple.key] = "\(tuple.value)"
        }
        self.context = context?.isEmpty == false ? context : nil

        let custom = customProperties?.reduce(into: [String: String]()) { dict, tuple in
            guard tuple.key != "context" else { return }
            dict[tuple.key] = "\(tuple.value)"
        }
        self.custom = custom?.isEmpty == false ? custom : nil
    }
}

public struct PostlesNotification: Decodable {
    public let id: Int
    public let contentType: NotificationType
    public let content: NotificationContent
    let readAt: Date?
    let expiresAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case contentType
        case content
        case readAt
        case expiresAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        contentType = try container.decode(NotificationType.self, forKey: .contentType)
        switch contentType {
        case .banner:
            content = try container.decode(BannerNotification.self, forKey: .content)
        case .alert:
            content = try container.decode(AlertNotification.self, forKey: .content)
        case .html:
            content = try container.decode(HtmlNotification.self, forKey: .content)
        }
        readAt = try container.decodeIfPresent(Date.self, forKey: .readAt)
        expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
    }
}
