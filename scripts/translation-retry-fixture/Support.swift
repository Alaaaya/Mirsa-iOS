import Foundation
enum AppLanguage { case arabic, english, german, kurmanji, sorani }
enum AppLanguageStore { static var snapshot: AppLanguage { .arabic } }
enum ArabicIPALocalizer { struct Item { let id: String; let text: String } }
struct DiscoverySession { let accessToken: String }
final class KeychainSessionStore {}
struct SafeMetadataHTTP {}
enum WebBackendConfig { static let defaultProject = "https://fixture.invalid"; static let defaultPublishableKey = "fixture" }
struct DiscoveryAuthClient {
    init(projectURL: URL, publishableKey: String, store: KeychainSessionStore, http: SafeMetadataHTTP, existingOnly: Bool) {}
    func token(forceRefresh: Bool) async throws -> String { "fixture" }
}
enum ForgeClient { static var account = UUID(); static func fixUserID(_ token: String) throws -> UUID { account } }
struct Package { let online: [String: String]? }
struct RuntimeArabicBackendTranslator {
    static var failIssue = false
    static func defaultEndpoint() -> URL? { URL(string: "https://fixture.invalid") }
    func dictionary(bundleID: String, revision: String, items: [ArabicIPALocalizer.Item]) async throws -> Package {
        if Self.failIssue { throw URLError(.badServerResponse) }
        return Package(online: ["activation": "fixture"])
    }
    static func fastAttemptGroups(_ items: [ArabicIPALocalizer.Item]) -> [[ArabicIPALocalizer.Item]] {
        stride(from: 0, to: items.count, by: 16).map { Array(items[$0..<min($0 + 16, items.count)]) }
    }
    static func queueReceipt(_ reply: [String: Any], sources: [String]) -> [[String: Any]]? { RuntimeTranslationHTTP.receipted ? sources.map { ["source": $0] } : nil }
}
struct RuntimeTranslationHTTP {
    static var receipted = true
    static var submitted = 0
    func post(_ endpoint: URL, token: String, activation: String?, object: [String: Any]) async throws -> [String: Any] {
        Self.submitted += (object["items"] as? [[String: String]])?.count ?? 0
        return ["bundleId": object["bundleId"]!, "revision": object["revision"]!]
    }
}
