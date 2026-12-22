import XCTest
@testable import Postles

final class LinkSecurityTests: XCTestCase {

    private func makePostles(store: UserDefaults?, allowedSchemes: [String] = []) -> Postles {
        let postles = Postles(
            store: store,
            cache: NotificationCache(store: store, directory: nil),
            keychain: Keychain(service: "PostlesTests.\(UUID().uuidString)")
        )
        postles.initialize(config: Config(apiKey: "pk_test", urlEndpoint: "https://postles.test", inAppDelegate: nil, allowedSchemes: allowedSchemes))
        return postles
    }

    private func newStore() -> UserDefaults? {
        UserDefaults(suiteName: "PostlesTests.\(UUID().uuidString)")
    }

    func testLookalikeHostIsNotAPostlesLink() throws {
        let postles = makePostles(store: newStore())
        let link = try XCTUnwrap(URL(string: "https://postles.test.evil.example/c?r=https%253A%252F%252Fexample.com"))

        XCTAssertFalse(postles.isPostlesDeepLink(url: link.absoluteString))
        XCTAssertNil(postles.redirectURL(for: link))
    }

    func testCustomSchemeRedirectNeedsAllowlist() throws {
        let link = try XCTUnwrap(URL(string: "https://postles.test/c?r=otherapp%253A%252F%252Fpay"))

        XCTAssertNil(makePostles(store: newStore()).redirectURL(for: link))
        XCTAssertEqual(makePostles(store: newStore(), allowedSchemes: ["otherapp"]).redirectURL(for: link)?.absoluteString, "otherapp://pay")
    }

    func testNavigationWithoutLinkTapIsCancelled() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com"))

        guard case .ignore = InAppNavigation(url: url, type: .other, isMainFrame: true) else {
            return XCTFail("navigation without a link tap must be cancelled and open nothing")
        }
    }

    func testDeviceIdSurvivesReinitialization() {
        let store = newStore()
        let first = makePostles(store: store).deviceId
        let second = makePostles(store: store).deviceId

        XCTAssertEqual(first, second)
    }
}
