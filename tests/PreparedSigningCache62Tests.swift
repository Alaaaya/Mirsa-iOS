import XCTest
@testable import Mirsa

final class PreparedSigningCache62Tests: XCTestCase {
    func testExactOptionsAndComponentBytesBindConsentRetry() throws {
        let options = PersonalProjectOptions()
        let original = try PersonalInjectionProof.preparationIdentity(options, hashes: ["one": "sha-a", "two": "sha-b"])
        XCTAssertEqual(original.count, 64)
        XCTAssertEqual(original, try PersonalInjectionProof.preparationIdentity(options, hashes: ["two": "sha-b", "one": "sha-a"]))
        XCTAssertNotEqual(original, try PersonalInjectionProof.preparationIdentity(options, hashes: ["one": "changed", "two": "sha-b"]))
        var changed = options
        changed.displayName = "Changed without draft revision"
        XCTAssertNil(changed.draftRevision)
        XCTAssertNotEqual(original, try PersonalInjectionProof.preparationIdentity(changed, hashes: ["one": "sha-a", "two": "sha-b"]))
        changed = options; changed.attemptID = UUID()
        XCTAssertNotEqual(original, try PersonalInjectionProof.preparationIdentity(changed, hashes: ["one": "sha-a", "two": "sha-b"]))
    }
    func testPreparationOptionsDoNotCollapseWithSameDraftRevision() throws {
        var options = PersonalProjectOptions(); options.draftRevision = "same"
        let base = try PersonalInjectionProof.preparationIdentity(options, hashes: [:])
        func differs(_ edit: (inout PersonalProjectOptions) -> Void) throws {
            var next = options; edit(&next)
            XCTAssertNotEqual(base, try PersonalInjectionProof.preparationIdentity(next, hashes: [:]))
        }
        try differs { $0.bundleID = "org.example.changed" }
        try differs { $0.removeExtensions = true }
        try differs { $0.translateToArabic = true }
        try differs { $0.iconPNG = Data([1, 2, 3]) }
        try differs { $0.customEntitlements = Data([4, 5]) }
        try differs { $0.soundReplacements = [.init(targetPath: "Tone.caf", sha256: "sound", fileExtension: "caf")] }
        try differs { $0.injectionOrder = ["component"] }
        try differs { $0.useLoader = true }
    }
}
