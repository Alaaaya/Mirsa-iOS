import XCTest
import Security
@testable import Bootstrap
final class BootstrapTests: XCTestCase {
    func testForcedFirstIssuanceFailureDurable6813ThenOwnerRecovery() async throws {
        let owner = UUID(); ForgeClient.account = owner
        let bundle = "com.mirsa.fixture.bootstrap"
        let revision = String(repeating: "a", count: 64)
        let items = (0..<6813).map { ArabicIPALocalizer.Item(id: "\($0)", text: "Public menu \($0)") }
        let job = try RuntimeTranslationBootstrap.create(bundle: bundle, revision: revision, items: items, endpoint: RuntimeArabicBackendTranslator.defaultEndpoint()!)
        let config = try RuntimeTranslationBootstrap.configuration(job)
        XCTAssertTrue(RuntimeTranslationBootstrap.validConfiguration(config, bundle: bundle, revision: revision))
        // Cross-language production-key handoff. Deleted by the fixture harness, never uploaded as an artifact.
        if let export = ProcessInfo.processInfo.environment["MIRSA_BOOTSTRAP_EXPORT"] {
            let url = URL(fileURLWithPath: export)
            try JSONSerialization.data(withJSONObject: config).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        XCTAssertFalse(RuntimeTranslationBootstrap.validConfiguration(config, bundle: bundle, revision: String(repeating: "b", count: 64)))
        XCTAssertEqual(Set(config.keys), Set(["version", "intentId", "bundleId", "revision", "installationId", "endpoint", "keyThumbprint", "publicKey", "privateKey"]))
        XCTAssertFalse(String(data: try JSONSerialization.data(withJSONObject: config), encoding: .utf8)!.contains(owner.uuidString))
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("TranslationBootstrapOutbox")
        let file = root.appendingPathComponent(job.intentId + ".json")
        let diskBytes = try Data(contentsOf: file)
        XCTAssertFalse(String(data: diskBytes, encoding: .utf8)!.contains("privateKey"))
        // Decode from disk, not an in-memory handoff. This is durable serialization proof, not an iPhone process-restart claim.
        XCTAssertEqual(try JSONDecoder().decode(RuntimeTranslationBootstrap.Intent.self, from: diskBytes).items.count, 6813)
        RuntimeTranslationHTTP.failIssue = true
        await RuntimeTranslationBootstrap.resume()
        XCTAssertEqual(try JSONDecoder().decode(RuntimeTranslationBootstrap.Intent.self, from: Data(contentsOf: file)).items.count, 6813)
        XCTAssertEqual(RuntimeTranslationHTTP.registered, job.intentId)
        ForgeClient.account = UUID(); RuntimeTranslationHTTP.registered = nil
        await RuntimeTranslationBootstrap.resume()
        XCTAssertNil(RuntimeTranslationHTTP.registered)
        ForgeClient.account = owner; RuntimeTranslationHTTP.failIssue = false; RuntimeTranslationHTTP.receipted = false
        await RuntimeTranslationBootstrap.resume()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        RuntimeTranslationHTTP.receipted = true; RuntimeTranslationHTTP.submitted = []
        await RuntimeTranslationBootstrap.resume()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(RuntimeTranslationHTTP.submitted.count, 6813)
        XCTAssertEqual(RuntimeTranslationHTTP.lastInstallation, job.installationId)
    }
}
