import XCTest

final class GuestDiagnosticExportUITests: XCTestCase {
    func testContainerMenuWiresDiagnosticExport() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ios-app/Apps/AppsView.swift")
        let src = try String(contentsOf: path, encoding: .utf8)
        XCTAssertTrue(src.contains("تصدير تشخيص الحاوية"))
        XCTAssertTrue(src.contains("GuestProvenanceDiagnostic.export(bundleID:"))
        XCTAssertTrue(src.contains("guard !diagnosticExporting else { return }"))
        XCTAssertTrue(src.contains("ForgeShareSheet(url: $0.url)"))
        XCTAssertTrue(src.contains("MirsaGuestFileInventory.export(bundleID:"))
    }
}
