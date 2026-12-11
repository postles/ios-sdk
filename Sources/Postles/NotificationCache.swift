import Foundation

final class NotificationCache {

    static let syncLimit = 100

    private enum StoreKey: String {
        case notificationsFetchedAt
        case pendingConsumes
    }

    private let store: UserDefaults?
    private let fileURL: URL?
    private let lock = NSLock()

    init(store: UserDefaults?, directory: URL?) {
        self.store = store
        self.fileURL = directory?.appendingPathComponent("notifications.json")
    }

    static var defaultDirectory: URL? {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Postles", isDirectory: true)
    }

    var pendingConsumes: [Int] {
        locked { pendingIds }
    }

    func needsSync(maxAge: TimeInterval, now: Date = Date()) -> Bool {
        locked {
            guard let fetchedAt = store?.object(forKey: StoreKey.notificationsFetchedAt.rawValue) as? Date,
                  let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return true }
            let age = now.timeIntervalSince(fetchedAt)
            return age < 0 || age >= maxAge
        }
    }

    func notifications(screen: String, now: Date = Date()) -> [PostlesNotification] {
        locked {
            let hidden = Set(pendingIds)
            guard let fileURL, let data = try? Data(contentsOf: fileURL),
                  let notifications = try? JSONDecoder.postles.decode([PostlesNotification].self, from: data) else { return [] }
            return notifications.filter {
                !hidden.contains($0.id)
                    && $0.content.isShown(on: screen)
                    && ($0.expiresAt ?? .distantFuture) > now
            }
        }
    }

    func replace(with entries: [[String: Any]], complete: Bool, now: Date = Date()) {
        locked {
            writeEntries(entries)
            if complete {
                store?.set(now, forKey: StoreKey.notificationsFetchedAt.rawValue)
            } else {
                store?.removeObject(forKey: StoreKey.notificationsFetchedAt.rawValue)
            }
        }
    }

    func markStale() {
        locked {
            store?.removeObject(forKey: StoreKey.notificationsFetchedAt.rawValue)
        }
    }

    func remove(id: Int) {
        locked {
            guard let entries = readEntries() else { return }
            writeEntries(entries.filter { ($0["id"] as? Int) != id })
        }
    }

    func addPendingConsume(id: Int) {
        locked {
            guard !pendingIds.contains(id) else { return }
            store?.set(pendingIds + [id], forKey: StoreKey.pendingConsumes.rawValue)
        }
    }

    func removePendingConsume(id: Int) {
        locked {
            store?.set(pendingIds.filter { $0 != id }, forKey: StoreKey.pendingConsumes.rawValue)
        }
    }

    func clear() {
        locked {
            store?.removeObject(forKey: StoreKey.notificationsFetchedAt.rawValue)
            store?.removeObject(forKey: StoreKey.pendingConsumes.rawValue)
            if let fileURL {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    static func entries(from page: Data) throws -> [[String: Any]] {
        guard let body = try JSONSerialization.jsonObject(with: page) as? [String: Any],
              let results = body["results"] as? [[String: Any]] else {
            throw URLError(.cannotParseResponse)
        }
        return results
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private var pendingIds: [Int] {
        store?.array(forKey: StoreKey.pendingConsumes.rawValue) as? [Int] ?? []
    }

    private func readEntries() -> [[String: Any]]? {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
    }

    private func writeEntries(_ entries: [[String: Any]]) {
        guard let fileURL, let data = try? JSONSerialization.data(withJSONObject: entries) else { return }
        var directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
