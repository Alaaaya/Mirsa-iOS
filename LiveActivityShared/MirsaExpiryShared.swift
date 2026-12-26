import Foundation

// Shared between the Mirsa app and the existing MirsaLiveActivity widget extension
// (same bundle ID, same App Group). Contains only app names, bundle IDs, kinds and
// expiry dates — never tokens, paths, profiles or container data.

struct MirsaExpiryWidgetItem: Codable, Hashable {
    let name: String
    let bundleID: String?
    let kind: String          // "app" | "certificate"
    let expiresAt: Date
}

struct MirsaExpiryWidgetSnapshot: Codable, Equatable {
    let generatedAt: Date
    let items: [MirsaExpiryWidgetItem]
}

enum MirsaExpiryWidgetStore {
    static let appGroup = "group.com.alaa.mirsa"
    static let fileName = "mirsa-expiry-widget.json"
    static let renewURLPrefix = "mirsa://ai/renew"
    static let maxItems = 24

    static func containerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    static func fileURL(in container: URL?) -> URL? {
        (container ?? containerURL())?.appendingPathComponent(fileName)
    }

    /// App side: publishes a bounded, secret-free snapshot for the widget.
    @discardableResult
    static func save(_ snapshot: MirsaExpiryWidgetSnapshot, to container: URL? = nil) -> Bool {
        guard let url = fileURL(in: container) else { return false }
        let capped = MirsaExpiryWidgetSnapshot(
            generatedAt: snapshot.generatedAt,
            items: Array(snapshot.items.sorted { $0.expiresAt < $1.expiresAt }.prefix(maxItems))
        )
        guard let data = try? JSONEncoder().encode(capped), data.count <= 64 * 1024 else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Widget side: loads the latest published snapshot (nil when unavailable).
    static func load(from container: URL? = nil) -> MirsaExpiryWidgetSnapshot? {
        guard let url = fileURL(in: container),
              let data = try? Data(contentsOf: url), data.count <= 64 * 1024,
              let snapshot = try? JSONDecoder().decode(MirsaExpiryWidgetSnapshot.self, from: data) else { return nil }
        return snapshot
    }

    /// Deep link that only opens Mirsa and queues an approval-gated renewal.
    static func renewURL(appID: String?) -> URL? {
        guard let appID, !appID.isEmpty else { return URL(string: renewURLPrefix) }
        var components = URLComponents(string: renewURLPrefix)
        components?.queryItems = [URLQueryItem(name: "app", value: appID)]
        return components?.url
    }

    static func isRenewURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "mirsa" && url.host == "ai" && url.path == "/renew"
    }

    static func renewAppID(from url: URL) -> String? {
        guard isRenewURL(url) else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "app" })?.value
    }
}
