import Foundation
import UIKit

public class Postles {

    enum StoreKey: String {
        case externalId
        case anonymousId
        case deviceId
    }

    public enum ErrorSource {
        case getNotifications
        case consumeNotification
        case popupWebView
    }

    public static let shared = Postles()

    public var externalId: String? {
        didSet {
            if externalId != oldValue {
                self.notificationCache.clear()
            }
            self.keychain.set(externalId, forKey: StoreKey.externalId.rawValue)
        }
    }
    public var anonymousId: String {
        didSet {
            if anonymousId != oldValue {
                self.notificationCache.clear()
            }
            self.store?.set(anonymousId, forKey: StoreKey.anonymousId.rawValue)
        }
    }
    private(set) var deviceId: String {
        didSet {
            self.store?.set(deviceId, forKey: StoreKey.deviceId.rawValue)
        }
    }
    private var config: Config? {
        didSet {
            if let config = config {
                self.network = NetworkManager(config: config)
            }
        }
    }

    public static let defaultInAppCacheMaxAge: TimeInterval = 5 * 60
    private static let inAppFetchThrottle: TimeInterval = 30

    var network: NetworkManager?
    private let store: UserDefaults?
    private let keychain: Keychain
    private let notificationCache: NotificationCache
    private var lastInAppFetch: Date?
    private var foregroundObservers: [NSObjectProtocol] = []

    private var inAppDelegate: InAppDelegate? {
        get { config?.inAppDelegate }
    }
    private var inAppController: UIViewController?

    private var user: Alias {
        Alias(anonymousId: self.anonymousId, externalId: self.externalId)
    }

    public convenience init() {
        let store = UserDefaults(suiteName: "Postles")
        self.init(store: store, cache: NotificationCache(store: store, directory: NotificationCache.defaultDirectory), keychain: Keychain(service: "Postles"))
    }

    init(store: UserDefaults?, cache: NotificationCache, keychain: Keychain) {
        self.store = store
        self.notificationCache = cache
        self.keychain = keychain

        let deviceId = store?.string(forKey: StoreKey.deviceId.rawValue) ?? UUID().uuidString
        store?.set(deviceId, forKey: StoreKey.deviceId.rawValue)
        self.deviceId = deviceId

        let externalIdKey = StoreKey.externalId.rawValue
        if let legacyExternalId = store?.string(forKey: externalIdKey), keychain.set(legacyExternalId, forKey: externalIdKey) {
            store?.removeObject(forKey: externalIdKey)
        }

        if let anonymousId = store?.string(forKey: StoreKey.anonymousId.rawValue) {
            self.anonymousId = anonymousId
            self.externalId = keychain.string(forKey: externalIdKey) ?? store?.string(forKey: externalIdKey)
        } else {
            // Keychain items outlive an uninstall, so a fresh install must not inherit the previous user
            keychain.set(nil, forKey: externalIdKey)
            self.anonymousId = UUID().uuidString
            store?.set(self.anonymousId, forKey: StoreKey.anonymousId.rawValue)
        }
    }

    /// Initialize the library with the required API key and URL endpoint
    ///
    /// **This must be called before any other methods**
    ///
    /// - Parameters:
    ///     - apiKey: A generated public API key
    ///     - urlEndpoint: The based domain of the hosted Postles instance
    ///     - allowedSchemes: Schemes besides `https` that a tracked link may redirect to
    ///
    @discardableResult
    public static func initialize(
        apiKey: String,
        urlEndpoint: String,
        inAppDelegate: InAppDelegate? = nil,
        inAppCacheMaxAge: TimeInterval = Postles.defaultInAppCacheMaxAge,
        allowedSchemes: [String] = [],
        launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Postles {
        return Self.shared.initialize(apiKey: apiKey, urlEndpoint: urlEndpoint, inAppDelegate: inAppDelegate, inAppCacheMaxAge: inAppCacheMaxAge, allowedSchemes: allowedSchemes, launchOptions: launchOptions)
    }

    @discardableResult
    public func initialize(
        apiKey: String,
        urlEndpoint: String,
        inAppDelegate: InAppDelegate? = nil,
        inAppCacheMaxAge: TimeInterval = Postles.defaultInAppCacheMaxAge,
        allowedSchemes: [String] = [],
        launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Postles {
        return self.initialize(config: Config(
            apiKey: apiKey,
            urlEndpoint: urlEndpoint,
            inAppDelegate: inAppDelegate,
            inAppCacheMaxAge: inAppCacheMaxAge,
            allowedSchemes: allowedSchemes
        ), launchOptions: launchOptions)
    }

    @discardableResult
    public func initialize(
        config: Config,
        launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Postles {
        self.config = config
        self.boot()
        return self
    }

    private func boot() {
        self.notificationCache.markStale()
        self.observeForeground()
        if inAppDelegate?.autoShow == true {
            Task { @MainActor in
                await self.showLatestNotificationIfNeeded()
            }
        }
    }

    private func observeForeground() {
        self.foregroundObservers.forEach { NotificationCenter.default.removeObserver($0) }
        self.foregroundObservers = []

        var names: [Notification.Name] = [UIApplication.didBecomeActiveNotification]
        if #available(iOS 13.0, *) {
            names.append(UIScene.didActivateNotification)
        }

        self.foregroundObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.notificationCache.markStale()
                guard let self, self.inAppDelegate?.autoShow == true else { return }
                Task { @MainActor in
                    await self.showLatestNotificationIfNeeded()
                }
            }
        }
    }

    deinit {
        self.foregroundObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// Identify a given user
    ///
    /// This can be used either for anonymous or known users. When a user transitions from
    /// anonymous to known, call identify again to automatically alias ther users together.
    ///
    /// Call identify whenever user traits (attributes) change to make sure they are updated.
    ///
    /// - Parameters:
    ///     - id: An optional known user identifier
    ///     - email: Optional email address of the user
    ///     - phone: Optional phone number of the user
    ///     - traits: Attributes of the user
    ///
    public func identify(id: String, email: String? = nil, phone: String? = nil, traits: [String: Any] = [:]) {
        self.identify(identity: Identity(
            anonymousId: self.anonymousId,
            externalId: id,
            phone: phone,
            email: email,
            traits: traits
        ))
    }

    /// Identify a given user
    ///
    /// This can be used either for anonymous or known users. When a user transitions from
    /// anonymous to known, call identify again to automatically alias ther users together.
    ///
    /// Call identify whenever user traits (attributes) change to make sure they are updated.
    ///
    /// - Parameters:
    ///     - identity: An object representing a Postles user identity
    ///
    public func identify(identity: Identity) {
        self.checkInit()

        if self.externalId == nil, let externalId = identity.externalId {
            self.alias(anonymousId: anonymousId, externalId: externalId)
        }
        
        self.externalId = identity.externalId
        self.network?.post(path: "identify", object: identity)
    }

    /// Alias an anonymous user to a known user
    ///
    /// Calling alias will only work once, repeated calls will do nothing.
    ///
    /// **This method is automatically called by `identify` and should not need
    /// to be manually called**
    ///
    /// - Parameters:
    ///     - anonymousId: The internal anonymous identifier of the user
    ///     - externalId: The known user identifier
    ///
    public func alias(anonymousId: String, externalId: String) {
        self.checkInit()
        self.externalId = externalId
        self.network?.post(path: "alias", object: Alias(anonymousId: anonymousId, externalId: externalId))
    }

    /// Track an event
    ///
    /// Send events for both anonymous and identified users to Postles to
    /// trigger journeys or lists.
    ///
    /// - Parameters:
    ///     - event: A string name of the event
    ///     - properties: A dictionary of attributes associated to the event
    ///     - geo: Where the event happened. Leave as `nil` to use the location
    ///       the request came from, or pass `.noLocation` to store none
    ///
    public func track(event: String, properties: [String: Any], geo: EventLocation? = nil) {
        self.checkInit()
        let event = Event(
            name: event,
            anonymousId: self.anonymousId,
            externalId: self.externalId,
            data: properties,
            geo: geo
        )
        self.postEvent(event)
    }

    /// Register device and push notifications
    ///
    /// This method registers the current device. It is intended to send up the
    /// push notification token, but can also be used to know what device the
    /// user is using.
    ///
    /// - Parameters:
    ///     - token: An optional push notification token
    ///
    public func register(token: Data?) {
        self.checkInit()
        let device = Device(
            anonymousId: self.anonymousId,
            deviceId: self.deviceId,
            externalId: self.externalId,
            token: token?.hexString
        )
        self.network?.post(path: "devices", object: device)
    }

    public typealias Cursor = String
    public func getNofications() async throws -> Page<PostlesNotification> {
        let user = self.user
        guard let network = self.network else { throw NetworkError() }
        await self.retryPendingConsumes(network: network, user: user)
        let data = try await network.getData(path: "notifications", user: user)
        let page = try JSONDecoder.postles.decode(Page<PostlesNotification>.self, from: data)
        if self.isCurrent(user: user) {
            self.notificationCache.replace(with: try NotificationCache.entries(from: data), complete: page.nextCursor == nil)
        }
        return page
    }

    /// Cached unread notifications listing `screen`, refreshed first when the cache is empty or stale
    public func getNotifications(screen: String) async throws -> [PostlesNotification] {
        self.checkInit()
        if self.notificationCache.needsSync(maxAge: self.config?.inAppCacheMaxAge ?? Postles.defaultInAppCacheMaxAge) {
            try await self.syncNotifications()
        }
        return self.notificationCache.notifications(screen: screen)
    }

    private func syncNotifications() async throws {
        let user = self.user
        guard let network = self.network else { throw NetworkError() }
        await self.retryPendingConsumes(network: network, user: user)

        var entries: [[String: Any]] = []
        var cursor: Cursor?
        repeat {
            let data = try await network.getData(path: "notifications", user: user, cursor: cursor)
            let page = try JSONDecoder.postles.decode(Page<PostlesNotification>.self, from: data)
            entries += try NotificationCache.entries(from: data)
            cursor = page.results.isEmpty ? nil : page.nextCursor
        } while cursor != nil && entries.count < NotificationCache.syncLimit

        if self.isCurrent(user: user) {
            self.notificationCache.replace(with: Array(entries.prefix(NotificationCache.syncLimit)), complete: true)
        }
    }

    private func retryPendingConsumes(network: NetworkManager, user: Alias) async {
        for id in self.notificationCache.pendingConsumes {
            do {
                try await network.put(path: "notifications/\(id)", object: user)
                self.notificationCache.removePendingConsume(id: id)
            } catch {
                continue
            }
        }
    }

    private func isCurrent(user: Alias) -> Bool {
        user.anonymousId == self.anonymousId && user.externalId == self.externalId
    }

    /// Fetch the current user's topic preferences
    ///
    /// Returns the public topics for the project along with the current user's
    /// state for each one, including the per-channel master switches
    /// (`kind == .channel`). Pass the `nextCursor` from a previous page to
    /// fetch the next page of results.
    ///
    /// - Parameters:
    ///     - cursor: An optional pagination cursor returned by a previous call
    ///
    public func getTopics(cursor: String? = nil) async throws -> Page<Topic> {
        self.checkInit()
        guard let network = self.network else { throw NetworkError() }
        var path = "subscriptions"
        if let cursor, let encoded = cursor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            path += "?cursor=\(encoded)"
        }
        return try await network.get(path: path, user: self.user)
    }

    /// Fetch the current user's topic preferences grouped by channel
    ///
    /// Returns one section per channel, arranged the way a preference center
    /// renders it: the channel's master switch, the topics nested under it,
    /// whether those topics are paused because the master is off, and whether
    /// the master can be turned back on from the app.
    ///
    public func getTopicChannels() async throws -> [TopicChannel] {
        self.checkInit()
        guard let network = self.network else { throw NetworkError() }
        let list: TopicChannelList = try await network.get(path: "subscriptions/channels", user: self.user)
        return list.channels
    }

    /// Update a single topic for the current user
    ///
    /// Flips one public topic between subscribed and unsubscribed. Turning a
    /// channel master back on where consent has to come from the handset
    /// throws `PostlesError.resubscribeLocked`.
    ///
    /// - Parameters:
    ///     - id: The identifier of the topic to update
    ///     - state: The desired state. The API only accepts `.subscribed` and
    ///       `.unsubscribed`, so `.notOptedIn` is sent as `.unsubscribed`.
    ///
    public func setTopic(id: Int, state: TopicState) async throws {
        self.checkInit()
        guard let network = self.network else { throw NetworkError() }
        let update = TopicStateUpdate(
            anonymousId: self.anonymousId,
            externalId: self.externalId,
            state: state
        )
        try await network.put(path: "subscriptions/\(id)", object: update, user: self.user)
    }

    /// Update many topics for the current user in a single request
    ///
    /// Saves a whole preference screen at once, applied by the API as one
    /// read-modify-write so rapid toggles cannot clobber each other. At most
    /// 100 updates per call, and every identifier must be a public topic of
    /// the project or none of the updates are applied.
    ///
    /// - Parameters:
    ///     - updates: The topics to change and the state to set each one to
    ///
    public func setTopics(_ updates: [TopicUpdate]) async throws {
        self.checkInit()
        guard let network = self.network else { throw NetworkError() }
        try await network.put(path: "subscriptions", object: updates, user: self.user)
    }

    /// Subscribe the current user to a single topic
    ///
    /// - Parameters:
    ///     - id: The identifier of the topic to subscribe to
    ///
    public func subscribeTopic(id: Int) async throws {
        try await self.setTopic(id: id, state: .subscribed)
    }

    /// Unsubscribe the current user from a single topic
    ///
    /// - Parameters:
    ///     - id: The identifier of the topic to unsubscribe from
    ///
    public func unsubscribeTopic(id: Int) async throws {
        try await self.setTopic(id: id, state: .unsubscribed)
    }

    @available(*, deprecated, message: "Renamed to getTopics(cursor:). Topics the user has never opted in to are reported as .unsubscribed here.", renamed: "getTopics(cursor:)")
    public func getSubscriptions(cursor: String? = nil) async throws -> Page<SubscriptionPreference> {
        let page = try await self.getTopics(cursor: cursor)
        return Page(
            results: page.results.map { SubscriptionPreference(topic: $0) },
            nextCursor: page.nextCursor
        )
    }

    @available(*, deprecated, renamed: "setTopic(id:state:)")
    public func setSubscription(id: Int, state: SubscriptionState) async throws {
        try await self.setTopic(id: id, state: state.topicState)
    }

    @available(*, deprecated, renamed: "subscribeTopic(id:)")
    public func subscribe(id: Int) async throws {
        try await self.subscribeTopic(id: id)
    }

    @available(*, deprecated, renamed: "unsubscribeTopic(id:)")
    public func unsubscribe(id: Int) async throws {
        try await self.unsubscribeTopic(id: id)
    }

    public func showLatestNotification() async {
        await MainActor.run { self.lastInAppFetch = Date() }
        do {
            let notifications = try await self.getNofications()
            await self.offer(notifications: notifications.results)
        } catch {
            self.inAppDelegate?.onError(error: error, source: .getNotifications)
        }
    }

    /// Runs the `InAppDelegate.onNew` flow over the notifications for `screen`
    public func showLatestNotification(screen: String) async {
        do {
            let notifications = try await self.getNotifications(screen: screen)
            await self.offer(notifications: notifications)
        } catch {
            self.inAppDelegate?.onError(error: error, source: .getNotifications)
        }
    }

    private func offer(notifications: [PostlesNotification]) async {
        for notification in notifications {
            if let response = await self.inAppDelegate?.onNew(notification: notification) {
                switch response {
                case .show: await self.show(notification: notification)
                case .consume: await self.consume(notification: notification)
                case .skip: continue
                }
            }
        }
    }

    @MainActor
    func showLatestNotificationIfNeeded() async {
        if let lastInAppFetch, (0..<Self.inAppFetchThrottle).contains(Date().timeIntervalSince(lastInAppFetch)) {
            return
        }
        self.lastInAppFetch = Date()
        await self.showLatestNotification()
    }

    @MainActor
    public func show(notification: PostlesNotification) async {
        let viewController = UIApplication
            .shared
            .connectedScenes
            .compactMap {$0 as? UIWindowScene}
            .flatMap { $0.windows }
            .last { $0.isKeyWindow }?
            .rootViewController
        guard let viewController,
                  viewController.presentedViewController == nil,
                  inAppController == nil,
                  let inAppController = InAppModalViewController(notification: notification, delegate: self) else { return }

        viewController.present(inAppController, animated: false)
        self.inAppController = inAppController

        if notification.content.readOnShow ?? false {
            await self.consume(notification: notification)
        }
    }

    public func consume(notification: PostlesNotification) async {
        self.notificationCache.remove(id: notification.id)
        do {
            try await self.network?.put(path: "notifications/\(notification.id)", object: self.user)
        } catch let error {
            self.notificationCache.addPendingConsume(id: notification.id)
            self.inAppDelegate?.onError(error: error, source: .consumeNotification)
        }
    }

    public func dismiss(notification: PostlesNotification) async {
        await MainActor.run {
            inAppController?.dismiss(animated: false)
            inAppController = nil
        }

        await self.consume(notification: notification)
    }

    /// Handle deeplink navigation
    ///
    /// To allow for click tracking, all emails are click-wrapped in a Postles url
    /// that then needs to be unwrapped for navigation purposes. This method
    /// checks to see if a given URL is a Postles URL and if so, unwraps the url,
    /// triggers the unwrapped URL and calls the Postles API to register that the
    /// URL was executed. The unwrapped URL is only opened when it is `https` or
    /// its scheme is listed in `allowedSchemes`.
    ///
    /// - Parameters:
    ///     - universalLink: The URL that the app is trying to open
    ///
    @discardableResult
    public func handle(universalLink: URL) -> Bool {
        guard let redirectUrl = self.redirectURL(for: universalLink) else {
            return false
        }

        /// Run the URL so that the redirect events get triggered at API
        var request = URLRequest(url: universalLink)
        request.httpMethod = "GET"
        self.network?.process(request: request)

        /// Manually redirect to the URL included in the parameter
        open(url: redirectUrl)
        return true
    }

    /// Handle push notification receipt
    ///
    /// Push notifications may come with an internal redirect to execute when
    /// the notification is opened. This method opens a URL if one is provided
    /// and returns if there was a match or not.
    ///
    /// - Parameters:
    ///     - application: The application surounding the context of the notification
    ///     - userInfo: The dictionary of attributes included in the notification
    ///
    @discardableResult
    public func handle(userInfo: [AnyHashable: Any]) -> Bool {

        if userInfo["postles"] == nil {
            return false
        }
        self.notificationCache.markStale()

        /// Silent notifications exist only to trigger the in-app check, so they always fetch
        if let silentNotification = userInfo["aps"] as? [String: AnyObject],
           silentNotification["content-available"] as? Int == 1,
           silentNotification["alert"] == nil {
            Task { @MainActor in
                await self.showLatestNotification()
            }
            return true
        }

        if inAppDelegate?.autoShow == true {
            Task { @MainActor in
                await self.showLatestNotificationIfNeeded()
            }
        }

        /// Handle opening the app from tapping on a notification
        if let _ = userInfo["method"] as? String,
           let urlString = userInfo["url"] as? String,
           let url = URL(string: urlString) {
            if !handle(universalLink: url) {
                open(url: url)
            }
            return true
        }
        return false
    }

    public func isPostlesDeepLink(url: String) -> Bool {
        guard let endpoint = self.config?.urlEndpoint,
              let base = URLComponents(string: endpoint),
              let baseHost = base.host?.lowercased(),
              let link = URLComponents(string: url) else {
            return false
        }
        let clickPath = (base.path.hasSuffix("/") ? String(base.path.dropLast()) : base.path) + "/c"
        return link.scheme?.lowercased() == base.scheme?.lowercased()
            && link.host?.lowercased() == baseHost
            && link.effectivePort == base.effectivePort
            && link.path == clickPath
    }

    func redirectURL(for universalLink: URL) -> URL? {
        guard isPostlesDeepLink(url: universalLink.absoluteString),
              let redirect = URLComponents(url: universalLink, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "r" })?.value,
              // The platform percent-encodes `r` before adding it to the query, so it is decoded once more here
              let url = URL(string: redirect.removingPercentEncoding ?? redirect),
              let scheme = url.scheme?.lowercased() else {
            return nil
        }
        let allowedSchemes = Set((self.config?.allowedSchemes ?? []).map { $0.lowercased() })
        return scheme == "https" || allowedSchemes.contains(scheme) ? url : nil
    }

    private func open(url: URL) {
        // NSUserActivity raises for a `webpageURL` that is not http or https
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            UIApplication.shared.open(url)
            return
        }

        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = url

        if #available(iOS 13.0, *) {
            // SceneDelegate apps
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
               let delegate = scene.delegate {
                delegate.scene?(scene, continue: activity)
            }
        } else {
            // AppDelegate-only apps
            let _ = UIApplication.shared.delegate?.application?(
                UIApplication.shared,
                continue: activity,
                restorationHandler: { _ in }
            )
        }
    }

    /// Reset session such that a new anonymous ID is generated
    ///
    public func reset() {
        self.anonymousId = UUID().uuidString
        self.externalId = nil
    }

    private func checkInit() {
        assert(self.config != nil, "You must initialize the Postles library before calling any methods")
    }

    private func postEvent(_ event: Event, retries: Int = 3) {
        self.network?.post(path: "events", object: [event]) { [weak self] error in
            if error != nil {
                if retries <= 0 { return }
                self?.postEvent(event, retries: (retries - 1))
            }
        }
    }
}

extension Postles: InAppModelViewControllerDelegate {
    var useDarkMode: Bool { inAppDelegate?.useDarkMode ?? false }

    func didDisplay(notification: PostlesNotification) {
        inAppDelegate?.didDisplay(notification: notification)
    }

    func handle(action: InAppAction, context: [String : Any], notification: PostlesNotification) {
        Task { @MainActor in
            if action == .dismiss {
                await self.dismiss(notification: notification)
            }
            self.inAppDelegate?.handle(action: action, context: context, notification: notification)
        }
    }

    func onError(error: any Error, source: Postles.ErrorSource) {
        inAppDelegate?.onError(error: error, source: source)
    }
}
