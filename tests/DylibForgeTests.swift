import XCTest
@testable import Mirsa

final class DylibForgeTests: XCTestCase {
    func testNameValidation() {
        XCTAssertTrue(DylibForgeClient.isValidName("MyLibrary"))
        XCTAssertTrue(DylibForgeClient.isValidName("a-1_2"))
        XCTAssertFalse(DylibForgeClient.isValidName(""))
        XCTAssertFalse(DylibForgeClient.isValidName("1abc"))
        XCTAssertFalse(DylibForgeClient.isValidName("has space"))
        XCTAssertFalse(DylibForgeClient.isValidName("üñï"))
        XCTAssertFalse(DylibForgeClient.isValidName(String(repeating: "a", count: 65)))
    }

    func testCodeByteCountIsUTF8Bytes() {
        XCTAssertEqual(DylibForgeClient.codeByteCount("abc"), 3)
        // The reported case: 482 Arabic chars are 964 UTF-8 bytes — far
        // below the 512000 limit, so it must never be called "too big".
        let arabic = String(repeating: "م", count: 482)
        XCTAssertEqual(DylibForgeClient.codeByteCount(arabic), 964)
        XCTAssertLessThan(DylibForgeClient.codeByteCount(arabic), DylibForgeClient.maxCodeBytes)
    }

    func testServerErrorMapping() throws {
        let tooBig = try JSONSerialization.data(withJSONObject: ["error": "code_size_max_512000_bytes"])
        XCTAssertEqual(DylibForgeClient.serverMessage(tooBig),
                       DylibForgeText.codeTooBig(DylibForgeClient.maxCodeBytes))
        let name = try JSONSerialization.data(withJSONObject: ["error": "name"])
        XCTAssertEqual(DylibForgeClient.serverMessage(name), DylibForgeText.nameInvalid)
        let size = try JSONSerialization.data(withJSONObject: ["error": "request_size"])
        XCTAssertEqual(DylibForgeClient.serverMessage(size), DylibForgeText.requestSize)
        let limit = try JSONSerialization.data(withJSONObject: ["error": "daily_limit_10"])
        XCTAssertEqual(DylibForgeClient.serverMessage(limit), DylibForgeText.dailyLimit)
        // Unknown codes are shown verbatim — never replaced by a client guess.
        let other = try JSONSerialization.data(withJSONObject: ["error": "something_new"])
        XCTAssertEqual(DylibForgeClient.serverMessage(other), "something_new")
        XCTAssertNil(DylibForgeClient.serverMessage(Data("{}".utf8)))
    }

    func testNewTextsAreNonEmpty() {
        XCTAssertFalse(DylibForgeText.nameEmpty.isEmpty)
        XCTAssertFalse(DylibForgeText.registrationUnavailable.isEmpty)
        XCTAssertFalse(DylibForgeText.registrationRateLimited.isEmpty)
        XCTAssertFalse(DylibForgeText.requestSize.isEmpty)
    }
}
