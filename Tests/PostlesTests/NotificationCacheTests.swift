import UIKit
import XCTest
@testable import Postles

final class NotificationCacheTests: XCTestCase {

    private var postles: Postles!
    private var cache: NotificationCache!

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
        let store = UserDefaults(suiteName: "PostlesTests.\(UUID().uuidString)")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        cache = NotificationCache(store: store, directory: directory)
        postles = Postles(store: store, cache: cache, keychain: Keychain(service: "PostlesTests.\(UUID().uuidString)"))
        launch()
    }

    private func launch(maxAge: TimeInterval = Postles.defaultInAppCacheMaxAge) {
        postles.initialize(config: Config(apiKey: "pk_test", urlEndpoint: "https://postles.test", inAppDelegate: nil, inAppCacheMaxAge: maxAge))
        postles.network?.urlSession = StubURLProtocol.session
    }

    private func lookupRequests(after markStale: () async -> Void) async throws -> [String] {
        serve([notification(id: 1, screens: ["home"])])
        _ = try await postles.getNotifications(screen: "home")
        await markStale()
        StubURLProtocol.requests = []
        _ = try await postles.getNotifications(screen: "home")
        return requestLog
    }

    private func notification(id: Int, screens: [String]? = nil, expiresAt: String? = nil) -> [String: Any] {
        var content: [String: Any] = ["title": "Title \(id)", "body": "Body"]
        content["screens"] = screens
        var notification: [String: Any] = ["id": id, "content_type": "banner", "content": content]
        notification["expires_at"] = expiresAt
        return notification
    }

    private func page(_ results: [[String: Any]], nextCursor: String? = nil) -> Data {
        var body: [String: Any] = ["results": results]
        body["next_cursor"] = nextCursor
        return try! JSONSerialization.data(withJSONObject: body)
    }

    private func serve(_ results: [[String: Any]]) {
        let body = page(results)
        StubURLProtocol.handler = { _ in (200, body) }
    }

    private var requestLog: [String] {
        StubURLProtocol.requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" }
    }

    func testFreshCacheAnswersScreenLookupWithoutNetwork() async throws {
        serve([notification(id: 1, screens: ["home"]), notification(id: 2, screens: ["profile"]), notification(id: 3)])
        _ = try await postles.getNotifications(screen: "home")
        StubURLProtocol.requests = []

        let matches = try await postles.getNotifications(screen: "Home")

        XCTAssertEqual(matches.map(\.id), [1])
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testUnscopedNotificationOnlyReturnedWithoutScreen() async throws {
        serve([notification(id: 1, screens: ["home"]), notification(id: 2)])

        let all = try await postles.getNofications()
        let home = try await postles.getNotifications(screen: "home")

        XCTAssertEqual(all.results.map(\.id), [1, 2])
        XCTAssertEqual(home.map(\.id), [1])
    }

    func testLaunchRefreshesFreshCache() async throws {
        let requests = try await lookupRequests { launch() }

        XCTAssertEqual(requests, ["GET /api/client/notifications"])
    }

    func testForegroundRefreshesFreshCacheWithAutoShowOff() async throws {
        let requests = try await lookupRequests {
            await MainActor.run { NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil) }
            await MainActor.run {}
        }

        XCTAssertEqual(requests, ["GET /api/client/notifications"])
    }

    func testPostlesPushRefreshesFreshCache() async throws {
        let requests = try await lookupRequests {
            postles.handle(userInfo: ["postles": true, "aps": ["alert": "Hello"]])
        }

        XCTAssertEqual(requests, ["GET /api/client/notifications"])
    }

    func testMaxAgeDecidesWhenLookupFetches() async throws {
        launch(maxAge: 60)
        serve([notification(id: 1, screens: ["home"])])
        let entries = [notification(id: 1, screens: ["home"])]

        cache.replace(with: entries, complete: true, now: Date().addingTimeInterval(-59))
        _ = try await postles.getNotifications(screen: "home")
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)

        cache.replace(with: entries, complete: true, now: Date().addingTimeInterval(-61))
        _ = try await postles.getNotifications(screen: "home")
        XCTAssertEqual(requestLog, ["GET /api/client/notifications"])
    }

    func testExpiredNotificationIsNotReturned() async throws {
        let hoursFromNow = { (hours: Double) in DateFormatter.jsonDateFormat.string(from: Date().addingTimeInterval(hours * 3600)) }
        serve([
            notification(id: 1, screens: ["home"], expiresAt: hoursFromNow(-3)),
            notification(id: 2, screens: ["home"], expiresAt: hoursFromNow(3)),
        ])

        let matches = try await postles.getNotifications(screen: "home")

        XCTAssertEqual(matches.map(\.id), [2])
    }

    func testFailedConsumeIsHiddenAndRetriedOnNextFetch() async throws {
        let body = page([notification(id: 1, screens: ["home"]), notification(id: 2, screens: ["home"])])
        StubURLProtocol.handler = { request in request.httpMethod == "PUT" ? (500, Data()) : (200, body) }
        let before = try await postles.getNotifications(screen: "home")

        await postles.consume(notification: try XCTUnwrap(before.first))
        _ = try await postles.getNofications()
        let after = try await postles.getNotifications(screen: "home")
        XCTAssertEqual(after.map(\.id), [2])

        StubURLProtocol.handler = { _ in (200, body) }
        StubURLProtocol.requests = []
        _ = try await postles.getNofications()
        XCTAssertEqual(requestLog, ["PUT /api/client/notifications/1", "GET /api/client/notifications"])
    }

    func testResetEmptiesCache() async throws {
        serve([notification(id: 1, screens: ["home"])])
        _ = try await postles.getNotifications(screen: "home")

        postles.reset()
        serve([])
        StubURLProtocol.requests = []

        let matches = try await postles.getNotifications(screen: "home")

        XCTAssertTrue(matches.isEmpty)
        XCTAssertEqual(requestLog, ["GET /api/client/notifications"])
    }

    func testSyncFollowsCursorIntoCache() async throws {
        let first = page([notification(id: 1, screens: ["home"])], nextCursor: "next")
        let second = page([notification(id: 2, screens: ["home"])])
        StubURLProtocol.handler = { request in
            (200, request.url?.query == "cursor=next" ? second : first)
        }

        _ = try await postles.getNotifications(screen: "home")
        StubURLProtocol.requests = []
        let matches = try await postles.getNotifications(screen: "home")

        XCTAssertEqual(matches.map(\.id), [1, 2])
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }
}

final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) -> (Int, Data))?
    static var requests: [URLRequest] = []

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }()

    static func reset() {
        handler = nil
        requests = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let (status, data) = Self.handler?(request) ?? (500, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
