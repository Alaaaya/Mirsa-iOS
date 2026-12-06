@testable import ApplePackage
import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1
import XCTest

final class StoreReauthProtocolTests: XCTestCase {
    private actor Signer: SAPRequestSigning {
        func sign(_ body: Data) throws -> Data { Data([1]) }
    }
    private actor Proof: StoreAMDProviding {
        func headers() async throws -> [String: String] { [:] }
        func provision(_ challenge: Data) async throws {}
        func reset() async throws {}
        func synchronize(dateHeader: String?) async throws {}
    }
    private func account() -> Account {
        Account(email: "reader@example.invalid", password: "", appleId: "reader@example.invalid",
                store: "143441", firstName: "", lastName: "", passwordToken: "test",
                directoryServicesIdentifier: "12345", cookie: [], storeFront: "143441-1,34")
    }
    private func mismatch(_ target: String) -> [String: Any] {
        ["failureType": "-128", "metrics": ["dialogId": "MZCommerce.CountryMismatch"],
         "dialog": ["okButtonAction": ["kind": "Goto", "url": target]]]
    }
    func testDSIDPriorityAndASCIIValidation() {
        XCTAssertEqual(Authenticator.resolvedDSID(body: "123", header: "456", cookies: []), "123")
        XCTAssertEqual(Authenticator.resolvedDSID(body: "１２３", header: "456", cookies: []), "456")
        XCTAssertNil(Authenticator.resolvedDSID(body: true, header: "٤٥٦", cookies: []))
        let cookie = Cookie(name: "mz_at_ssl-789", value: "test", path: "/", httpOnly: true, secure: true)
        XCTAssertEqual(Authenticator.resolvedDSID(body: nil, header: nil, cookies: [cookie]), "789")
    }
    func testTelephoneHints() {
        XCTAssertEqual(Authenticator.regionalStorefront(for: "+86 138-1234-5678"), "143465")
        XCTAssertEqual(Authenticator.regionalStorefront(for: "0091 98765 43210"), "143467")
        XCTAssertNil(Authenticator.regionalStorefront(for: "reader@example.invalid"))
        XCTAssertNil(Authenticator.regionalStorefront(for: "+٩١٩٨٧٦٥٤٣٢١٠"))
    }
    func testStorefrontFallbackAndHeaderSafety() throws {
        var value = account()
        XCTAssertEqual(try value.commerceStoreFront(), "143441-1,34")
        value.storeFront = nil
        XCTAssertEqual(try value.commerceStoreFront(), "143441")
        value.storeFront = "143441-1\r\nInjected: yes"
        XCTAssertEqual(try value.commerceStoreFront(), "143441")
    }
    func testCountryRedirectValidation() {
        let root = "https://itunes.apple.com/WebObjects/MZStore.woa/wa/resetAndRedirect"
        XCTAssertEqual(Purchase.correctedStorefront(fields: mismatch(root + "?dsf=143480"), previous: "143441-1,34"), "143480-1,34")
        for target in [root + "?dsf=143480&dsf=143441", root + "?dsf=１２３",
                       root.replacingOccurrences(of: "https:", with: "http:") + "?dsf=143480",
                       root.replacingOccurrences(of: "itunes.apple.com", with: "itunes.apple.com.example.invalid") + "?dsf=143480",
                       root.replacingOccurrences(of: "itunes.apple.com", with: "user@itunes.apple.com") + "?dsf=143480"] {
            XCTAssertNil(Purchase.correctedStorefront(fields: mismatch(target), previous: "143441-1"))
        }
    }
    func testLoginUsesSameDSIDStorefrontBeforeRequestHeader() async throws {
        let fields: [String: Any] = ["dsPersonId": "12345", "passwordToken": "test"]
        let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)
        let response = HTTPClient.Response(host: "auth.itunes.apple.com", status: .ok, version: .http1_1,
            headers: HTTPHeaders([("X-Apple-Request-Store-Front", "143480-7")]), body: buffer)
        let session = try Authenticator(endpoint: XCTUnwrap(URL(string: "https://auth.itunes.apple.com/login")),
            deviceIdentifier: "001122334455", signer: Signer(), amd: Proof(), executor: { _ in response })
        let result = try await session.authenticate(email: "reader@example.invalid", password: "test", existingAccount: account())
        XCTAssertEqual(result.storeFront, "143441-1,34")
        XCTAssertEqual(result.appleId, "reader@example.invalid")
    }
    private actor Replay {
        let response: HTTPClient.Response
        var count = 0
        init(_ response: HTTPClient.Response) { self.response = response }
        func execute(_ request: HTTPClient.Request) -> HTTPClient.Response { count += 1; return response }
        func calls() -> Int { count }
    }

    func testCountryMismatchRetriesOnlyOnce() async throws {
        let fields = mismatch("https://itunes.apple.com/WebObjects/MZStore.woa/wa/resetAndRedirect?dsf=143480")
        let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
        var body = ByteBufferAllocator().buffer(capacity: data.count)
        body.writeBytes(data)
        let replay = Replay(HTTPClient.Response(host: "buy.itunes.apple.com", status: .ok,
            version: .http1_1, headers: HTTPHeaders(), body: body))
        let app = Software(id: 123, bundleID: "test.app", name: "Test", version: "1", price: 0,
            artistName: "", sellerName: "", description: "", averageUserRating: 0, userRatingCount: 0,
            artworkUrl: "", screenshotUrls: [], minimumOsVersion: "15", releaseDate: "", primaryGenreName: "")
        var value = account()
        do {
            try await Purchase.purchaseWithParams(account: &value, app: app, guid: "001122334455",
                pricingParameters: "STDQ", proof: Proof(), executor: { request in await replay.execute(request) })
            XCTFail("Repeated mismatch must stop")
        } catch let error as StoreProductDiagnostic {
            XCTAssertEqual(error.failureType, "-128")
        }
        let calls = await replay.calls()
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(value.storeFront, "143480-1,34")
    }

    func testFiniteCommerceActions() {
        XCTAssertEqual(Purchase.commerceAction(fields: ["failureType": "3038"]), .termsRequired)
        XCTAssertEqual(Purchase.commerceAction(fields: ["failureType": "5111"]), .accountSetupRequired)
        XCTAssertEqual(Purchase.commerceAction(fields: ["customerMessage": "Subscription Required"]), .subscriptionRequired)
        XCTAssertEqual(Purchase.commerceAction(fields: ["metrics": ["dialogId": "BillingReview"]]), .accountSetupRequired)
        XCTAssertNil(Purchase.commerceAction(fields: ["failureType": "2042"]))
    }

}
