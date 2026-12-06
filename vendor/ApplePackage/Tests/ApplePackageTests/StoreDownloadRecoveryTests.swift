@testable import ApplePackage
import Foundation
import AsyncHTTPClient
import Testing
import CStoreAMD
import NIOCore
import NIOPosix
import NIOConcurrencyHelpers

struct StoreDownloadRecoveryTests {
    private var fixtureSoftware: Software {
        Software(id: 123, bundleID: "example.app", name: "Fixture", version: "1.0", price: 0,
                 artistName: "", sellerName: "", description: "", averageUserRating: 0,
                 userRatingCount: 0, artworkUrl: "", screenshotUrls: [], minimumOsVersion: "15.0",
                 releaseDate: "", primaryGenreName: "")
    }

    @Test
    func `full Turkish storefront survives persistence and every download retry request`() throws {
        var account = fixtureAccount
        // Synthetic fixture, not a guessed production storefront suffix.
        account.storeFront = "143480-7,29 t:fixture"
        account.pod = "25"
        account.cookie = [Cookie(name: "session", value: "fixture-cookie", path: "/", domain: ".itunes.apple.com", httpOnly: true, secure: true)]
        let saved = try JSONEncoder().encode(account)
        let restored = try JSONDecoder().decode(Account.self, from: saved)
        #expect(restored.storeFront == account.storeFront)
        #expect(Configuration.countryCode(for: restored.store) == "TR")
        for endpoint in [StoreDownloadEndpoint.volumeStore, .redownload, .update] {
            let original = try endpoint.url(pod: restored.pod, deviceIdentifier: "001122334455")
            let redirect = try #require(URL(string: "https://p37-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/volumeStoreDownloadProduct?guid=001122334455"))
            for url in [original, original, redirect] {
                let request = try endpoint.makeRequest(account: restored, app: fixtureSoftware, url: url,
                    guid: "001122334455", externalVersionID: "1234", amdHeaders: ["X-Apple-AMD": "fixture-proof"])
                #expect(request.headers.first(name: "X-Apple-Store-Front") == account.storeFront)
                #expect(request.headers.first(name: "X-Token") == account.passwordToken)
                #expect(request.headers.first(name: "X-Dsid") == account.directoryServicesIdentifier)
                #expect(request.headers.first(name: "Cookie") == "session=fixture-cookie")
                #expect(request.headers.first(name: "X-Apple-AMD") == "fixture-proof")
                #expect(request.url == url)
            }
        }
        let purchase = try Purchase.makeRequest(account: restored, app: fixtureSoftware, guid: "001122334455", pricingParameters: "STDQ")
        #expect(purchase.headers.first(name: "X-Apple-Store-Front") == account.storeFront)
        #expect(purchase.url.host == "p25-buy.itunes.apple.com")
        // Legacy or rejected full headers fall back to the numeric account storefront.
        var old = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        old.removeValue(forKey: "storeFront")
        let legacy = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(legacy.storeFront == nil)
        #expect(try legacy.commerceStoreFront() == "143480")
        for bad in ["TR", "143441-1", "143480-1\r\nX-Token: secret",
                    "143480-1\rInjected", "143480-1\nInjected", "143480-1\u{0}Injected",
                    "143480-1\tInjected", "143480-1\u{2028}Injected"] {
            var invalid = account; invalid.storeFront = bad
            #expect(try invalid.commerceStoreFront() == "143480")
        }
        var invalidAccount = account
        invalidAccount.store = "not-a-numeric-storefront"
        invalidAccount.storeFront = nil
        #expect(throws: StorefrontMetadataMissing.self) { try invalidAccount.commerceStoreFront() }
    }

    private var fixtureAccount: Account {
        Account(email: "owner@example.invalid", password: "private-password", appleId: "private-owner-id",
                store: "143480", firstName: "PrivateFirst", lastName: "PrivateLast", passwordToken: "private-token",
                directoryServicesIdentifier: "private-dsid", cookie: [])
    }

    @Test
    func `download diagnostics expose bounded response fields and redact account secrets`() {
        let fields: [String: Any] = ["failureType": 5002,
            "customerMessage": "Rejected owner@example.invalid private-password private-token private-owner-id private-dsid PrivateFirst PrivateLast https://private.invalid/path?token=secret",
            "dialog": "NEVER EXPOSE DIALOG", "passwordToken": "NEVER EXPOSE BODY"]
        for endpoint in [StoreDownloadEndpoint.volumeStore, .redownload, .update] {
            let error = StoreProductDiagnostic(endpoint: endpoint, status: 403, fields: fields, account: fixtureAccount)
            let text = error.localizedDescription
            #expect(error.httpStatus == 403)
            #expect(error.failureType == "5002")
            #expect(text.contains("HTTP 403"))
            #expect(text.contains("customerMessage"))
            for secret in ["owner@example.invalid", "private-password", "private-token", "private-owner-id", "private-dsid", "PrivateFirst", "PrivateLast", "https://", "NEVER EXPOSE"] {
                #expect(!text.contains(secret))
            }
            #expect((error.customerMessage?.count ?? 0) <= 320)
        }
        for code in ["<private>", "123456789", "token-value"] {
            let error = StoreProductDiagnostic(endpoint: .volumeStore, status: 500,
                fields: ["failureType": code, "customerMessage": String(repeating: "secret", count: 1000)], account: fixtureAccount)
            #expect(error.failureType == nil)
            #expect(error.customerMessage == nil)
        }
    }

    @Test
    func `download request credentials never reach external hosts or unapproved routes`() throws {
        let path = "/WebObjects/MZFinance.woa/wa/volumeStoreDownloadProduct"
        let forbidden = [
            "https://api.timbrd.com/apple/app-version", "https://apis.bilin.eu.org/history/123",
            "https://cdn.apple.com" + path, "https://p25-buy.itunes.apple.com.evil.invalid" + path,
            "http://p25-buy.itunes.apple.com" + path, "https://user:pass@buy.itunes.apple.com" + path,
            "https://buy.itunes.apple.com:8443" + path, "https://buy.itunes.apple.com" + path + "/extra",
            "https://downloaddispatch.itunes.apple.com/r/redownload/extra",
            "https://p25-buy.itunes.apple.com/other",
        ]
        for raw in forbidden {
            let url = try #require(URL(string: raw))
            #expect(throws: (any Error).self) { try StoreDownloadEndpoint.validatedURL(url) }
            #expect(throws: (any Error).self) {
                try StoreDownloadEndpoint.volumeStore.makeRequest(account: fixtureAccount, app: fixtureSoftware, url: url,
                    guid: "001122334455", externalVersionID: "", amdHeaders: ["X-Apple-AMD": "proof"])
            }
            var headers: [(String, String)] = []
            try StoreAMDHeaderScope.append(["X-Apple-AMD": "proof", "X-Apple-AMD-M": "machine"], to: &headers, url: url)
            #expect(headers.isEmpty)
        }
    }

    @Test
    func `download endpoints survive missing authentication endpoint`() throws {
        let endpoints = [
            "redownloadProduct": "https://downloaddispatch.itunes.apple.com/r/redownload",
            "updateProduct": "https://downloaddispatch.itunes.apple.com/up/updateProduct",
        ]
        let bags: [[String: Any]] = [endpoints, ["urlBag": endpoints]]
        for contents in bags {
            let data = try PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0)
            let bag = Bag.parse(data)
            #expect(bag.redownloadEndpoint?.absoluteString == endpoints["redownloadProduct"])
            #expect(bag.updateEndpoint?.absoluteString == endpoints["updateProduct"])
        }
    }

    @Test
    func `rejects unapproved download endpoints`() throws {
        for endpoint in [
            "http://downloaddispatch.itunes.apple.com/up/updateProduct",
            "https://downloaddispatch.itunes.apple.com.example.invalid/up/updateProduct",
            "https://user:password@downloaddispatch.itunes.apple.com/up/updateProduct",
            "https://downloaddispatch.itunes.apple.com/up/updateProduct?redirect=other",
            "https://downloaddispatch.itunes.apple.com/r/redownload",
        ] {
            let data = try PropertyListSerialization.data(fromPropertyList: ["urlBag": ["updateProduct": endpoint]], format: .xml, options: 0)
            #expect(Bag.parse(data).updateEndpoint == nil)
        }
    }

    @Test
    func `recovers empty responses but preserves explicit failures`() {
        let recoverable: [[String: Any]] = [[:], ["songList": [], "status": 0], ["failureType": 5002]]
        for response in recoverable {
            #expect(StoreDownloadEndpoint.requiresRedownload(response))
        }
        let failures: [[String: Any]] = [
            ["failureType": "9610"], ["status": -1], ["customerMessage": "Rejected"],
            ["dialog": [:]], ["songList": "invalid"], ["songList": [["metadata": [:]]]],
        ]
        for response in failures {
            #expect(!StoreDownloadEndpoint.requiresRedownload(response))
        }
    }

    @Test
    func `recovery must match the requested package`() throws {
        let app = Software(id: 123, bundleID: "example.app", name: "Fixture", version: "1.0",
                           artistName: "", sellerName: "", description: "", averageUserRating: 0,
                           userRatingCount: 0, artworkUrl: "", screenshotUrls: [], minimumOsVersion: "15.0",
                           releaseDate: "", primaryGenreName: "")
        let metadata: [String: Any] = ["itemId": 123, "softwareVersionExternalIdentifier": 456, "softwareVersionBundleId": "example.app"]
        let response: [String: Any] = ["songList": [["metadata": metadata]]]
        _ = try StoreDownloadEndpoint.validateRecoveryResponse(response, app: app, version: "456")
        for field in metadata.keys {
            var mismatched = metadata
            mismatched[field] = "wrong"
            #expect(throws: (any Error).self) {
                try StoreDownloadEndpoint.validateRecoveryResponse(["songList": [["metadata": mismatched]]], app: app, version: "456")
            }
        }
    }
    private enum BodyError: Error { case unexpected }
    private func payload(_ request: HTTPClient.Request) async throws -> [String: Any] {
        // Swift Testing runs on the cooperative executor. Blocking its workers on
        // syncShutdownGracefully deadlocks when all workers await shutdown callbacks.
        // Use NIO's shared loop and suspend while the request body is streamed.
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        let bytes = NIOLockedValueBox(Data())
        let body = try #require(request.body)
        try await body.stream(.init { part in
            guard case let .byteBuffer(buffer) = part else { return loop.makeFailedFuture(BodyError.unexpected) }
            bytes.withLockedValue { $0.append(contentsOf: buffer.readableBytesView) }
            return loop.makeSucceededFuture(())
        }).get()
        return try #require(PropertyListSerialization.propertyList(from: bytes.withLockedValue { $0 }, format: nil) as? [String: Any])
    }

    @Test func whatsappAndParkingProUseIdenticalCanonicalTransportWithoutIdentityOrVersionMixups() async throws {
        var owner = fixtureAccount
        owner.storeFront = "143480-7,29 t:fixture"; owner.pod = "25"
        owner.cookie = [Cookie(name: "session", value: "fixture-cookie", path: "/", domain: ".itunes.apple.com", httpOnly: true, secure: true)]
        let apps: [(Int64, String, String)] = [
            (310633997, "net.whatsapp.WhatsApp", "894893172"),
            (1479228698, "com.ParkingPro.CompanionApp", "900000001") // synthetic version, NOT an observed Apple version
        ]
        for (id, bundle, version) in apps {
            let app = Software(id: id, bundleID: bundle, name: "Fixture", version: "1.0", price: 0,
                artistName: "", sellerName: "", description: "", averageUserRating: 0, userRatingCount: 0,
                artworkUrl: "", screenshotUrls: [], minimumOsVersion: "", releaseDate: "", primaryGenreName: "")
            for selected in ["", version] {
                for endpoint in [StoreDownloadEndpoint.volumeStore, .redownload, .update] {
                    let url = try endpoint.url(pod: owner.pod, deviceIdentifier: "001122334455")
                    let request = try endpoint.makeRequest(account: owner, app: app, url: url,
                        guid: "001122334455", externalVersionID: selected, amdHeaders: ["X-Apple-AMD": "fixture-proof"])
                    let body = try await payload(request)
                    #expect(request.method.rawValue == "POST")
                    #expect((body["salableAdamId"] as? NSNumber)?.int64Value == id)
                    #expect(body["guid"] as? String == "001122334455")
                    #expect(body["serialNumber"] as? String == "0")
                    if selected.isEmpty { #expect(body[endpoint.externalVersionIDKey] == nil) }
                    else { #expect(body[endpoint.externalVersionIDKey] as? String == version) }
                    #expect(request.headers.first(name: "X-Token") == owner.passwordToken)
                    #expect(request.headers.first(name: "X-Dsid") == owner.directoryServicesIdentifier)
                    #expect(request.headers.first(name: "X-Apple-Store-Front") == owner.storeFront)
                    #expect(request.headers.first(name: "Cookie") == "session=fixture-cookie")
                    #expect(request.headers.first(name: "X-Apple-AMD") == "fixture-proof")
                    let error = StoreProductDiagnostic(endpoint: endpoint, status: 403, fields: [:], account: owner,
                        app: app, externalVersionID: selected, requestURL: url)
                    #expect(error.requestHost == url.host && error.requestPath == url.path)
                    #expect(!error.requiresLicense)
                }
            }
            for target in [try Purchase.purchaseURL(pod: owner.pod),
                           try #require(URL(string: "https://p37-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct"))] {
                let request = try Purchase.makeRequest(account: owner, app: app, guid: "001122334455",
                    pricingParameters: "STDQ", amdHeaders: ["X-Apple-AMD": "fixture-proof"], endpointURL: target)
                let body = try await payload(request)
                #expect(request.url == target)
                #expect(request.method.rawValue == "POST")
                // The purchase form uses a decimal string; download plists use an integer.
                #expect(body["salableAdamId"] as? String == String(id))
                #expect(body["appExtVrsId"] as? String == "0")
                #expect(body["pricingParameters"] as? String == "STDQ")
                #expect(body["price"] as? String == "0")
                #expect(body["guid"] as? String == "001122334455")
                #expect(request.headers.first(name: "X-Apple-AMD") == "fixture-proof")
                #expect(request.headers.first(name: "Cookie") == "session=fixture-cookie")
                #expect(request.headers.first(name: "X-Token") == owner.passwordToken)
                #expect(request.headers.first(name: "X-Dsid") == owner.directoryServicesIdentifier)
                #expect(request.headers.first(name: "X-Apple-Store-Front") == owner.storeFront)
            }
        }
        for raw in ["http://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct",
                    "https://buy.itunes.apple.com.evil.invalid/WebObjects/MZFinance.woa/wa/buyProduct",
                    "https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate",
                    "https://user:pass@buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct"] {
            #expect(throws: (any Error).self) { try Purchase.validatedPurchaseURL(#require(URL(string: raw))) }
        }
    }

}


extension StoreDownloadRecoveryTests {
    @Test func nativeKBSyncIsFreshAndFailClosedWithoutNetwork() throws {
        let first = try StoreDownloadEndpoint.kbSync(dsid: "123456789", guid: "001122334455")
        let second = try StoreDownloadEndpoint.kbSync(dsid: "123456789", guid: "001122334455")
        let bytes = try #require(Data(base64Encoded: first))
        #expect(bytes.count == 212)
        #expect(Array(bytes.prefix(4)) == [0, 4, 0, 3])
        #expect(first != second)
        for dsid in ["", "0", "not-a-dsid", "-1"] {
            #expect(throws: StoreAMDError.self) { try StoreDownloadEndpoint.kbSync(dsid: dsid, guid: "001122334455") }
        }
        for guid in ["", "00112233445", "00112233445566", "00112233445Z", "0011223344\n5"] {
            #expect(throws: StoreAMDError.self) { try StoreDownloadEndpoint.kbSync(dsid: "123456789", guid: guid) }
        }
        var output = [UInt8](repeating: 0, count: 212)
        var count = 0
        let status = output.withUnsafeMutableBufferPointer { out in
            mirsa_store_kbsync(123, nil, 6, out.baseAddress, out.count, &count)
        }
        #expect(status == 0)
    }

    @Test func entitlementProtocolPreservesTheAccountAndSelectedVersion() async throws {
        var owner = fixtureAccount
        owner.storeFront = "143480-7,29 t:fixture"
        owner.directoryServicesIdentifier = "123456789"
        owner.cookie = [Cookie(name: "session", value: "fixture-cookie", path: "/", domain: ".itunes.apple.com", httpOnly: true, secure: true)]
        let endpoint = StoreDownloadEndpoint.entitlement
        let url = try endpoint.url(pod: "44", deviceIdentifier: "001122334455")
        #expect(url.absoluteString == "https://downloaddispatch.itunes.apple.com/WebObjects/DownloadDispatch.woa/wa/ent/download?guid=001122334455")
        let kb = try StoreDownloadEndpoint.kbSync(dsid: owner.directoryServicesIdentifier, guid: "001122334455")
        for selected in ["", "894893172"] {
            let request = try endpoint.makeRequest(account: owner, app: fixtureSoftware, url: url,
                guid: "001122334455", externalVersionID: selected, amdHeaders: ["X-Apple-AMD": "fixture-proof"], kbSync: kb)
            let body = try await payload(request)
            #expect((body["salableAdamId"] as? NSNumber)?.int64Value == 123)
            #expect(body["kbsync"] as? String == kb)
            #expect(body["serialNumber"] as? String == "0")
            #expect(body["guid"] as? String == "001122334455")
            #expect(body["appExtVrsId"] == nil)
            #expect(body["externalVersionId"] as? String == (selected.isEmpty ? nil : selected))
            #expect(request.headers.first(name: "Content-Type") == "application/x-apple-plist")
            #expect(request.headers.first(name: "X-Token") == owner.passwordToken)
            #expect(request.headers.first(name: "X-Dsid") == owner.directoryServicesIdentifier)
            #expect(request.headers.first(name: "X-Apple-Store-Front") == owner.storeFront)
            #expect(request.headers.first(name: "X-Apple-AMD") == "fixture-proof")
            #expect(request.headers.first(name: "Cookie") == "session=fixture-cookie")
        }
        #expect(throws: StoreAMDError.self) {
            try endpoint.makeRequest(account: owner, app: fixtureSoftware, url: url, guid: "001122334455", externalVersionID: "894893172")
        }
        #expect(throws: (any Error).self) {
            try endpoint.makeRequest(account: owner, app: fixtureSoftware,
                url: #require(URL(string: "https://cdn.apple.com/WebObjects/DownloadDispatch.woa/wa/ent/download")),
                guid: "001122334455", externalVersionID: "894893172", kbSync: kb)
        }
    }

    @Test func commerceReauthenticationIsNotMissingOwnershipOrBlanket403() {
        for code in ["2034", "2042"] {
            let diagnostic = StoreProductDiagnostic(endpoint: .entitlement, status: 200,
                fields: ["failureType": code], account: fixtureAccount)
            #expect(diagnostic.requiresReauthentication)
            #expect(!diagnostic.requiresLicense)
        }
        let message = StoreProductDiagnostic(endpoint: .redownload, status: 403,
            fields: ["customerMessage": "Sign In to the iTunes Store"], account: fixtureAccount)
        #expect(!message.requiresReauthentication)
        let forbidden = StoreProductDiagnostic(endpoint: .redownload, status: 403, fields: [:], account: fixtureAccount)
        #expect(!forbidden.requiresReauthentication && !forbidden.requiresLicense)
    }
}

extension StoreDownloadRecoveryTests {
    @Test func diagnosticRefreshAndImmediateSignInAreDistinct() {
        for code in ["1008", "2034", "2042", "2002", "9610", "5002"] {
            let error = StoreProductDiagnostic(endpoint: .entitlement, status: 200,
                fields: ["failureType": code], account: fixtureAccount)
            #expect(error.isSessionExpired == ["1008", "2034", "2042"].contains(code))
            #expect(error.requiresImmediateReauthentication == (code == "2002"))
            #expect(error.requiresReauthentication == (error.isSessionExpired || error.requiresImmediateReauthentication))
        }
        let changed = StoreProductDiagnostic(endpoint: .entitlement, status: 200,
            fields: ["customerMessage": "Your password has changed."], account: fixtureAccount)
        #expect(changed.requiresImmediateReauthentication)
    }

    @Test func responseCookiesPreserveScopeOrderDeletionAndExpiry() throws {
        let url = try #require(URL(string: "https://downloaddispatch.itunes.apple.com/up/backgroundUpdateProduct"))
        var cookies: [Cookie] = []
        cookies.mergeResponseCookies([
            ("Set-Cookie", "first=one; Path=/; Secure"),
            ("Set-Cookie", "shared=two; Domain=.itunes.apple.com; Path=/; Secure"),
            ("Set-Cookie", "outside=bad; Domain=other.invalid; Path=/"),
            ("Set-Cookie", "past=gone; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/")
        ], url: url)
        #expect(cookies.map(\.name) == ["first", "shared"])
        cookies.mergeResponseCookies([("Set-Cookie", "first=new; Path=/; Secure")], url: url)
        #expect(cookies.map(\.value) == ["new", "two"])
        let sibling = try #require(URL(string: "https://buy.itunes.apple.com/"))
        #expect(cookies.buildCookieHeader(sibling).first?.1 == "shared=two")
        cookies.mergeResponseCookies([("Set-Cookie", "first=deleted; Max-Age=0; Path=/")], url: url)
        #expect(cookies.map(\.name) == ["shared"])
    }

    @Test func actualWireRetriesProofAndRedirectThenBackgroundWithoutLosingVersion() async throws {
        let client = Configuration.makeHTTPClient(redirectConfiguration: .disallow)
        defer { _ = client.shutdown() }
        var account = fixtureAccount
        account.directoryServicesIdentifier = "123456789"
        account.storeFront = "143480-7,29 t:fixture"
        var requests: [HTTPClient.Request] = []
        var challenges = 0
        let wire = StoreDownloadEndpoint.Wire(execute: { request in
            requests.append(request)
            let index = requests.count
            let fields: [String: Any] = index == 3 ? ["songList": []] : ["songList": [["fixture": true]]]
            let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
            var buffer = ByteBufferAllocator().buffer(capacity: data.count)
            buffer.writeBytes(data)
            return HTTPClient.Response(host: request.url.host ?? "", status: index == 2 ? .temporaryRedirect : .ok,
                version: .http1_1,
                headers: .init(index == 2
                    ? [("Location", "/WebObjects/DownloadDispatch.woa/wa/ent/download?guid=001122334455"), ("Set-Cookie", "session=updated; Path=/; Secure")]
                    : [("Set-Cookie", "proof=ready; Path=/; Secure")]), body: buffer)
        }, headers: { ["X-Apple-AMD": "fixture"] }, challenge: { _ in
            challenges += 1
            return challenges == 1
        }, sync: { _, _ in Data(repeating: 1, count: 212).base64EncodedString() })
        let result = try await StoreDownloadEndpoint.fetchProductWithFallback(client: client, account: &account,
            app: fixtureSoftware, deviceIdentifier: "001122334455", externalVersionID: "456", wire: wire)
        #expect(result["songList"] != nil)
        #expect(requests.count == 4)
        #expect(requests[0].url.path == "/WebObjects/DownloadDispatch.woa/wa/ent/download")
        #expect(requests[3].url.path == "/up/backgroundUpdateProduct")
        #expect(requests[2].headers.first(name: "Cookie")?.contains("session=updated") == true)
        for (index, request) in requests.enumerated() {
            let body = try await payload(request)
            #expect(body["serialNumber"] as? String == "0")
            #expect((body["salableAdamId"] as? NSNumber)?.int64Value == 123)
            #expect(body[index == 3 ? "appExtVrsId" : "externalVersionId"] as? String == "456")
            #expect((body["kbsync"] != nil) == (index != 3))
        }
    }

    @Test func actualWireNeverFallsBackOnAuthenticationOrTransportErrors() async throws {
        let client = Configuration.makeHTTPClient(redirectConfiguration: .disallow)
        defer { _ = client.shutdown() }
        for code in ["1008", "2002", "2034", "2042", "9610"] {
            var account = fixtureAccount
            account.directoryServicesIdentifier = "123456789"
            account.storeFront = "143480-7,29 t:fixture"
            var calls = 0
            let wire = StoreDownloadEndpoint.Wire(execute: { request in
                calls += 1
                let data = try PropertyListSerialization.data(fromPropertyList: ["failureType": code], format: .xml, options: 0)
                var buffer = ByteBufferAllocator().buffer(capacity: data.count); buffer.writeBytes(data)
                return HTTPClient.Response(host: request.url.host ?? "", status: .ok, version: .http1_1, headers: .init(), body: buffer)
            }, headers: { [:] }, challenge: { _ in false },
               sync: { _, _ in Data(repeating: 1, count: 212).base64EncodedString() })
            do {
                let result = try await StoreDownloadEndpoint.fetchProductWithFallback(client: client, account: &account,
                    app: fixtureSoftware, deviceIdentifier: "001122334455", externalVersionID: "", wire: wire)
                #expect(code == "9610" && result["failureType"] as? String == code)
            } catch let error as StoreProductDiagnostic {
                #expect(error.failureType == code)
            }
            #expect(calls == 1)
        }
    }
}
