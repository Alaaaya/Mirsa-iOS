import Foundation
import Security
enum AppLanguage { case arabic, english, german, kurmanji, sorani }
enum AppLanguageStore { static var snapshot: AppLanguage { .arabic } }
enum RuntimeTranslationError: Error { case invalid }
enum RuntimeTranslationRetry { struct Item: Codable { let id: String; let text: String } }
enum ArabicIPALocalizer { struct Item { let id: String; let text: String } }
struct DiscoverySession { let accessToken: String }
final class KeychainSessionStore { func load() -> DiscoverySession? { DiscoverySession(accessToken: "fixture") } }
struct SafeMetadataHTTP {}
enum WebBackendConfig { static let defaultProject = "https://fixture.invalid"; static let defaultPublishableKey = "fixture" }
struct DiscoveryAuthClient {
    init(projectURL: URL, publishableKey: String, store: KeychainSessionStore, http: SafeMetadataHTTP, existingOnly: Bool) {}
    func token(forceRefresh: Bool) async throws -> String { "fixture" }
}
enum ForgeClient { static var account = UUID(); static func fixUserID(_ token: String) throws -> UUID { account } }
enum IPAEditorService { static func validBundleID(_ value: String) -> Bool { value.hasPrefix("com.mirsa.fixture.") } }
enum DiscoveryURLPolicy { static func isSafe(_ url: URL) -> Bool { url.host == "fixture.invalid" } }
struct RuntimeArabicBackendTranslator {
    static func defaultEndpoint() -> URL? { URL(string: "https://fixture.invalid/runtime") }
    static func validOnline(_ value: [String: String]?, bundleID: String, revision: String) -> [String: String]? { value }
    func activationScope(_ token: String, account: UUID, bundle: String, revision: String, installation: String, capability: String) -> Bool { true }
    static func fastAttemptGroups(_ items: [ArabicIPALocalizer.Item]) -> [[ArabicIPALocalizer.Item]] {
        stride(from: 0, to: items.count, by: 16).map { Array(items[$0..<min($0 + 16, items.count)]) }
    }
    static func queueReceipt(_ reply: [String: Any], sources: [String]) -> [[String: Any]]? { RuntimeTranslationHTTP.receipted ? sources.map { ["source": $0] } : nil }
}
struct RuntimeTranslationHTTP {
    static var failIssue = true
    static var receipted = true
    static var submitted: Set<String> = []
    static var registered: String?
    static var lastInstallation: String?
    func post(_ endpoint: URL, token: String, activation: String? = nil, object: [String: Any]) async throws -> [String: Any] {
        switch object["action"] as? String {
        case "bootstrap_register":
            Self.registered = object["intentId"] as? String
            let der = Data(base64Encoded: object["publicKey"] as! String)!
            return ["bootstrap": ["version": 1, "intentId": Self.registered!, "state": "registered", "keyThumbprint": hash(der)]]
        case "issue":
            if Self.failIssue { throw URLError(.badServerResponse) }
            Self.lastInstallation = object["installationId"] as? String
            return ["online": ["activation": "fixture", "token": "fixture"]]
        default:
            let items = object["items"] as! [[String: String]]
            Self.submitted.formUnion(items.compactMap { $0["text"] })
            return ["bundleId": object["bundleId"]!, "revision": object["revision"]!]
        }
    }
}
import CryptoKit
func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
