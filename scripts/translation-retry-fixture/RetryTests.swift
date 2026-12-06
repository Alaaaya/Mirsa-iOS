import XCTest
@testable import Retry
final class RetryTests: XCTestCase {
    func test6813SurviveIssueFailureUnacknowledgedRepliesAndWrongAccount() async throws {
        let owner = UUID(); ForgeClient.account = owner
        let bundle = "com.mirsa.retry." + UUID().uuidString
        let revision = String(repeating: "a", count: 64)
        let items = (0..<6813).map { ArabicIPALocalizer.Item(id: "\($0)", text: "Public menu \($0)") }
        try RuntimeTranslationRetry.persist(account: owner, bundle: bundle, revision: revision, items: items)
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("TranslationOutbox")
        func stored() throws -> RuntimeTranslationRetry.Job? {
            try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap { try? JSONDecoder().decode(RuntimeTranslationRetry.Job.self, from: Data(contentsOf: $0)) }.first { $0.bundle == bundle }
        }
        RuntimeArabicBackendTranslator.failIssue = true
        await RuntimeTranslationRetry.resume()
        XCTAssertEqual(try stored()?.items.count, 6813)
        RuntimeArabicBackendTranslator.failIssue = false
        ForgeClient.account = UUID()
        await RuntimeTranslationRetry.resume()
        XCTAssertEqual(try stored()?.items.count, 6813)
        ForgeClient.account = owner
        RuntimeTranslationHTTP.receipted = false
        await RuntimeTranslationRetry.resume()
        XCTAssertEqual(try stored()?.items.count, 6813)
        RuntimeTranslationHTTP.receipted = true
        RuntimeTranslationHTTP.submitted = 0
        await RuntimeTranslationRetry.resume()
        XCTAssertNil(try stored())
        XCTAssertEqual(RuntimeTranslationHTTP.submitted, 6813)
    }
}
