# Changelog

## 1.2.0

- Deeplink redirects to a custom scheme now need that scheme in the new `allowedSchemes` option. Without it, `handle(universalLink:)` ignores any destination that is not `https` and returns `false`.
- A link counts as a Postles link only when its scheme, host and port match the configured `urlEndpoint` and its path is `/c`.
- In-app messages act on a link only when the user taps it in the main frame, and ignore script messages from embedded frames. The message WebView is inspectable in debug builds only.
- Release builds refuse a non-`https` endpoint and no longer print failed responses to the console.
- `deviceId` is stored and reused, so each install registers one device instead of one per launch.
- The external user id moves from `UserDefaults` to the Keychain (available after first unlock, this device only). The existing value is moved over on first launch.
- A missing app version or build number in `Info.plist` no longer crashes the app.
- The CocoaPods deployment target is iOS 13, matching Swift Package Manager.
