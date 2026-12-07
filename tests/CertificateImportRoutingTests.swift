import XCTest
@testable import Mirsa

final class CertificateImportRoutingTests: XCTestCase {
    func testSavedDefaultWins() {
        XCTAssertEqual(CertificateInstall.route(usableIDs: ["a", "b"], defaultID: "b"), .automatic("b"))
    }
    func testSingleWithoutDefault() {
        XCTAssertEqual(CertificateInstall.route(usableIDs: ["a"], defaultID: nil), .automatic("a"))
    }
    func testMultipleWithoutDefault() {
        XCTAssertEqual(CertificateInstall.route(usableIDs: ["a", "b"], defaultID: nil), .choose)
    }
    func testStaleDefaultDoesNotSelectFirst() {
        XCTAssertEqual(CertificateInstall.route(usableIDs: ["a", "b"], defaultID: "expired"), .choose)
    }
    func testNoCertificateAndCancellationNeverSelect() {
        XCTAssertEqual(CertificateInstall.route(usableIDs: [], defaultID: nil), .unavailable)
        XCTAssertEqual(CertificateInstall.route(usableIDs: ["a"], defaultID: "a", cancelled: true), .unavailable)
    }
}
