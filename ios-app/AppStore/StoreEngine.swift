import Foundation
import Logging
@preconcurrency import ApplePackage

struct MirsaStoreApp: Sendable, Equatable, Identifiable {
    let id: Int64
    let bundleID: String
    let name: String
    let version: String
    let price: Double?
    let artworkURL: String
    let platform: EntityType
    let requestedCountry: String?
    init(id: Int64, bundleID: String, name: String, version: String, price: Double?, artworkURL: String, requestedCountry: String? = nil, platform: EntityType = .iPhone) {
        self.platform = platform
        self.id = id; self.bundleID = bundleID; self.name = name; self.version = version
        self.price = price; self.artworkURL = artworkURL; self.requestedCountry = requestedCountry
    }
    /// Selected catalogue identity, reused for version lists without a redundant lookup.
    var software: Software {
        var result = Software(id: id, bundleID: bundleID, name: name, version: version, price: price,
                 artistName: "", sellerName: "", description: "", averageUserRating: 0,
                 userRatingCount: 0, artworkUrl: artworkURL, screenshotUrls: [], minimumOsVersion: "",
                 releaseDate: "", primaryGenreName: "")
        result.storeEntityType = platform
        return result
    }
    init(_ software: Software, requestedCountry: String? = nil, platform: EntityType = .iPhone) {
        self.platform = software.storeEntityType ?? platform
        self.requestedCountry = requestedCountry
        id = software.id; bundleID = software.bundleID; name = software.name
        version = software.version; price = software.price; artworkURL = software.artworkUrl
    }
}

struct MirsaStoreAccount: Sendable, Equatable {
    let email: String
    let country: String
    let name: String
}

enum MirsaStoreLogin: Sendable, Equatable {
    case signedIn(MirsaStoreAccount)
    case verificationRequired
}

protocol MirsaStoreAuthentication {
    func authenticate(email: String, password: String, code: String) async throws -> Account
    func authenticate(email: String, password: String, code: String, existingAccount: Account?) async throws -> Account
}

extension MirsaStoreAuthentication {
    func authenticate(email: String, password: String, code: String, existingAccount: Account?) async throws -> Account {
        try await authenticate(email: email, password: password, code: code)
    }
}

private struct AppleStoreAuthentication: MirsaStoreAuthentication {
    let authenticator: Authenticator
    let guid: String
    func authenticate(email: String, password: String, code: String) async throws -> Account {
        try await authenticate(email: email, password: password, code: code, existingAccount: nil)
    }
    func authenticate(email: String, password: String, code: String, existingAccount: Account?) async throws -> Account {
        do {
            return try await MirsaStoreGUIDLease.shared.run(guid: guid) {
                try await authenticator.authenticate(email: email, password: password, code: code, existingAccount: existingAccount)
            }
        }
        catch AuthenticationError.verificationCodeRequired { throw AuthenticationError.verificationCodeRequired }
        catch { throw MirsaStoreAuthDiagnostic(.wrapping(error, stage: .authentication)) }
    }
}

protocol MirsaStoreEngine {
    func configure(guid: String)
    func authentication() async throws -> any MirsaStoreAuthentication
    func search(term: String, country: String, limit: Int) async throws -> [Software]
    func lookup(bundleID: String, country: String) async throws -> Software
    func search(term: String, country: String, limit: Int, platform: EntityType) async throws -> [Software]
    func lookup(bundleID: String, country: String, platform: EntityType) async throws -> Software
    func catalogContains(app: Software, country: String) async throws -> Bool?
    func acquire(account: inout Account, app: Software) async throws
    func manifest(account: inout Account, app: Software, version: String?) async throws -> DownloadOutput
    func versions(account: inout Account, app: Software) async throws -> [String]
    func versionMetadata(account: inout Account, app: Software, version: String) async throws -> String
}

extension MirsaStoreEngine {
    func search(term: String, country: String, limit: Int, platform: EntityType) async throws -> [Software] {
        guard platform == .iPhone else { throw MirsaStoreError.serviceUnavailable }
        return try await search(term: term, country: country, limit: limit)
    }
    func lookup(bundleID: String, country: String, platform: EntityType) async throws -> Software {
        guard platform == .iPhone else { throw MirsaStoreError.serviceUnavailable }
        return try await lookup(bundleID: bundleID, country: country)
    }
    func catalogContains(app: Software, country: String) async throws -> Bool? { nil }
    func versionMetadata(account: inout Account, app: Software, version: String) async throws -> String {
        throw MirsaStoreError.serviceUnavailable
    }
}

/// ApplePackage still reads a process-wide GUID. Hold a cancellable lease for the
/// entire library call, including suspension, so another account cannot overwrite it.
actor MirsaStoreGUIDLease {
    static let shared = MirsaStoreGUIDLease()
    private var busy = false
    func run<T>(guid: String, operation: () async throws -> T) async throws -> T {
        while busy {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try Task.checkCancellation()
        busy = true
        defer { busy = false }
        Configuration.deviceIdentifier = guid
        return try await operation()
    }
}

final class ApplePackageStoreEngine: MirsaStoreEngine {
    private var guid = ""
    private func isolated<T>(_ operation: () async throws -> T) async throws -> T {
        try await MirsaStoreGUIDLease.shared.run(guid: guid, operation: operation)
    }

    func versionMetadata(account: inout Account, app: Software, version: String) async throws -> String {
        try await isolated { try await VersionLookup.getVersionMetadata(account: &account, app: app, versionID: version).displayVersion }
    }
    func configure(guid: String) {
        self.guid = guid
        APLogger.verbose = false
        APLogger.logger = Logger(label: "MirsaStore", factory: { _ in SwiftLogNoOpLogHandler() })
        // Do not call ApplePackage's file-backed account helpers.
    }
    func authentication() async throws -> any MirsaStoreAuthentication {
        do { return try await isolated { AppleStoreAuthentication(authenticator: try await Authenticator(), guid: guid) } }
        catch { throw MirsaStoreAuthDiagnostic(.wrapping(error, stage: .sapValidation)) }
    }
    func search(term: String, country: String, limit: Int) async throws -> [Software] {
        try await isolated { try await Searcher.search(term: term, countryCode: country, limit: limit) }
    }
    func lookup(bundleID: String, country: String) async throws -> Software {
        try await isolated { try await Lookup.lookup(bundleID: bundleID, countryCode: country) }
    }
    func search(term: String, country: String, limit: Int, platform: EntityType) async throws -> [Software] {
        let results = try await isolated { try await Searcher.search(term: term, countryCode: country, limit: limit, entityType: platform) }
        return results.filter { platform != .mac || $0.isValidatedMacApp }.map { var app = $0; app.storeEntityType = platform; return app }
    }
    func lookup(bundleID: String, country: String, platform: EntityType) async throws -> Software {
        var app = try await isolated { try await Lookup.lookup(bundleID: bundleID, countryCode: country, entityType: platform) }
        guard platform != .mac || app.isValidatedMacApp else { throw MirsaStoreError.serviceUnavailable }
        app.storeEntityType = platform
        return app
    }
    func catalogContains(app: Software, country: String) async throws -> Bool? {
        try await isolated { try await Lookup.catalogContains(bundleID: app.bundleID, appID: app.id, countryCode: country) }
    }
    func acquire(account: inout Account, app: Software) async throws {
        try MirsaStorePolicy.requireFree(app.price)
        try await isolated { try await Purchase.purchase(account: &account, app: app) }
    }
    func manifest(account: inout Account, app: Software, version: String?) async throws -> DownloadOutput {
        guard app.storeEntityType != .mac else { throw MirsaStoreError.macDownloadUnsupported }
        return try await isolated { try await Download.download(account: &account, app: app, externalVersionID: version, entityType: app.storeEntityType ?? .iPhone) }
    }
    func versions(account: inout Account, app: Software) async throws -> [String] {
        try await isolated { try await VersionFinder.list(account: &account, app: app, entityType: app.storeEntityType == .iPhone ? nil : app.storeEntityType) }
    }
}

extension EntityType {
    var catalogEntity: String {
        switch self { case .iPhone: "software"; case .iPad: "iPadSoftware"; case .appleTV: "tvSoftware"; case .mac: "macSoftware" }
    }
    var storeTitle: String {
        switch self { case .iPhone: "iOS"; case .iPad: "iPadOS"; case .appleTV: "tvOS"; case .mac: "Mac" }
    }
    var storeIcon: String {
        switch self { case .iPhone: "iphone"; case .iPad: "ipad"; case .appleTV: "appletv"; case .mac: "desktopcomputer" }
    }
}


enum StoreKnownSearch {
    static func retaining(_ apps: [MirsaStoreApp]) -> [MirsaStoreApp] {
        var seen: Set<Int64> = []
        return Array(apps.filter { seen.insert($0.id).inserted }.prefix(200))
    }
    static func candidates(_ apps: [MirsaStoreApp], query: String, excluding: Set<Int64>) -> [MirsaStoreApp] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let numericID = q.utf8.allSatisfy { (48...57).contains($0) }
        return Array(retaining(apps).filter {
            !excluding.contains($0.id) && (numericID ? String($0.id) == q :
                $0.name.localizedStandardContains(q) || $0.bundleID.localizedStandardContains(q))
        }.prefix(20))
    }
}

/// Successful, consistent catalogue responses only. Callers check HTTP status first.
enum StoreCatalogPresence {
    static func decode(_ data: Data, requested: Set<Int64>) throws -> Set<Int64> {
        struct Item: Decodable { let trackId: Int64 }
        struct Reply: Decodable { let resultCount: Int; let results: [Item] }
        guard data.count <= 2 * 1024 * 1024 else { throw MirsaStoreError.serviceUnavailable }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        let ids = Set(reply.results.map(\.trackId))
        guard reply.resultCount == reply.results.count, ids.count == reply.results.count,
              ids.isSubset(of: requested) else { throw MirsaStoreError.serviceUnavailable }
        return ids
    }
}
