import XCTest
@testable import Mirsa

final class BulkRenewExpiryTests: XCTestCase {
    private func provision(expiry: String, uuid: String = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE") -> Data {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>ExpirationDate</key><date>\(expiry)</date>
        <key>UUID</key><string>\(uuid)</string>
        </dict></plist>
        """
        return Data("CMS-HEADER".utf8) + Data(xml.utf8) + Data("CMS-TRAILER".utf8)
    }

    func testParsesExpiryFromEmbeddedMobileprovision() {
        let parsed = InstalledProvisionExpiry.parse(provision(expiry: "2030-01-02T03:04:05Z"))
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.uuid, "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
        XCTAssertEqual(InstalledProvisionExpiry.verdict(expires: parsed?.expires, now: Date(timeIntervalSince1970: 1_700_000_000)),
                       .renewed(parsed!.expires))
    }

    func testMissingExpiryIsNotSuccess() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>UUID</key><string>AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE</string>
        </dict></plist>
        """
        XCTAssertNil(InstalledProvisionExpiry.parse(Data(xml.utf8)))
        if case .failed = InstalledProvisionExpiry.verdict(expires: nil) {
            return
        }
        XCTFail("missing expiry must fail closed")
    }

    func testExpiredProfileIsNotSuccess() {
        let past = Date(timeIntervalSince1970: 1_600_000_000)
        if case .failed = InstalledProvisionExpiry.verdict(expires: past, now: Date(timeIntervalSince1970: 1_700_000_000)) {
            return
        }
        XCTFail("expired profile must fail closed")
    }

    func testUnreadableProvisionBytesAreRejected() {
        XCTAssertNil(InstalledProvisionExpiry.parse(Data("not-a-provision".utf8)))
        XCTAssertNil(InstalledProvisionExpiry.parse(Data()))
    }
}
