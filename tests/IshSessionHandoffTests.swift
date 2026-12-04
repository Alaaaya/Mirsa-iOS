import XCTest
@testable import Mirsa

final class IshSessionHandoffTests: XCTestCase {
    private var docs: URL!
    private let team = "A1B2C3D4E5"
    private let bundle = "com.alaa.mirsa"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        docs = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: docs) }

    private func payload(team: String? = nil, bundle: String? = nil, created: Date? = nil, extra: [String: Any] = [:]) throws -> Data {
        var d: [String: Any] = ["schema": 1, "email": "a@example.invalid", "spd": ["adsid": "x"],
                                "team": team ?? self.team, "bundle": bundle ?? self.bundle,
                                "created_at": created ?? now.addingTimeInterval(-60), "certificate": Data([1, 2])]
        for (k, v) in extra { d[k] = v }
        return try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
    }
    @discardableResult
    private func write(_ data: Data, name: String = ".mirsa-handoff-0123456789abcdef.plist") throws -> URL {
        let url = docs.appendingPathComponent(name); try data.write(to: url); return url
    }
    private func consume(team: String? = "A1B2C3D4E5", prefix: String? = "A1B2C3D4E5", bundle: String? = "com.alaa.mirsa",
                         stored: inout [IshSessionHandoff.Payload]) -> IshSessionHandoff.Outcome {
        var local: [IshSessionHandoff.Payload] = []
        let r = IshSessionHandoff.consume(documents: docs, ownTeam: team, ownAppIDPrefix: prefix, ownBundle: bundle, now: now) { local.append($0) }
        stored = local
        return r
    }
    private func handoffFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: docs.path)) ?? []).filter { $0.hasPrefix(".mirsa-handoff-") }
    }

    func testValidHandoffImportsEmailAndIsDeleted() throws {
        try write(try payload())
        var stored: [IshSessionHandoff.Payload] = []
        XCTAssertEqual(consume(stored: &stored), .imported)
        XCTAssertEqual(stored.map(\.email), ["a@example.invalid"])
        XCTAssertEqual(handoffFiles(), [])
    }

    func testStaleFutureWrongTeamWrongBundleAreDeletedAndNotStored() throws {
        let cases: [(Data, IshSessionHandoff.Outcome)] = [
            (try payload(created: now.addingTimeInterval(-3601)), .stale),
            (try payload(created: now.addingTimeInterval(3600)), .stale),
            (try payload(team: "Z9Y8X7W6V5"), .wrongTeam),
            (try payload(bundle: "com.other.app"), .wrongBundle),
        ]
        for (data, expected) in cases {
            try write(data)
            var stored: [IshSessionHandoff.Payload] = []
            XCTAssertEqual(consume(stored: &stored), expected)
            XCTAssertTrue(stored.isEmpty)
            XCTAssertEqual(handoffFiles(), [])
        }
        try write(try payload())
        var stored: [IshSessionHandoff.Payload] = []
        XCTAssertEqual(consume(prefix: "Z9Y8X7W6V5", stored: &stored), .wrongTeam)  // app-identifier prefix must match too
    }

    func testInvalidStructurePasswordAndDuplicatesAreDeleted() throws {
        for data in [Data("not a plist".utf8), try payload(extra: ["password": "never"]), try payload(extra: ["schema": 2]), try payload(extra: ["unknown": 1])] {
            try write(data)
            var stored: [IshSessionHandoff.Payload] = []
            XCTAssertEqual(consume(stored: &stored), .invalid)
            XCTAssertTrue(stored.isEmpty)
            XCTAssertEqual(handoffFiles(), [])
        }
        try write(try payload())
        try write(try payload(), name: ".mirsa-handoff-fedcba9876543210.plist")
        try write(Data([0]), name: ".mirsa-handoff-1111111111111111.partial")
        var stored: [IshSessionHandoff.Payload] = []
        XCTAssertEqual(consume(stored: &stored), .invalid)
        XCTAssertEqual(handoffFiles(), [])
    }

    func testOnlyOwnNamesAreTouched() throws {
        let other = docs.appendingPathComponent("user-document.plist")
        try Data("keep".utf8).write(to: other)
        XCTAssertFalse(IshSessionHandoff.isHandoffName(".mirsa-handoff-0123456789ABCDEF.plist"))
        XCTAssertFalse(IshSessionHandoff.isHandoffName("mirsa-handoff-0123456789abcdef.plist"))
        XCTAssertTrue(IshSessionHandoff.isHandoffName(".mirsa-handoff-0123456789abcdef.partial"))
        var stored: [IshSessionHandoff.Payload] = []
        XCTAssertEqual(consume(stored: &stored), .none)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testLocalizedNoticeExistsInAllLanguages() {
        XCTAssertFalse(MirsaTr.ckbKeys["login.ishHandoff"]?.isEmpty ?? true)
        XCTAssertFalse(MirsaTr.kmrKeys["login.ishHandoff"]?.isEmpty ?? true)
        XCTAssertNotEqual(L.t("login.ishHandoff"), "login.ishHandoff")
    }
}
