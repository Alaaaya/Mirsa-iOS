import Foundation
@preconcurrency import ApplePackage

/// Separate namespace from the legacy/server migration cleanup. Otherwise the
/// server capability check on a new launch would delete the native Apple session.
struct MirsaStoreNativeVault: MirsaStoreVault {
    private let base = MirsaStoreKeychain()
    func read(_ key: String) throws -> Data? { try base.read("native." + key) }
    func write(_ data: Data, key: String) throws { try base.write(data, key: "native." + key) }
    func remove(_ key: String) throws { try base.remove("native." + key) }
}

/// Registry and sessions use the same device-only Keychain service. Never derive keys from email.
struct MirsaStoreAccountVault: MirsaStoreVault {
    let base: any MirsaStoreVault
    let id: String
    private func key(_ key: String) -> String {
        id == "legacy" ? "native." + key : "native.accounts." + id + "." + key
    }
    func read(_ key: String) throws -> Data? { try base.read(self.key(key)) }
    func write(_ data: Data, key: String) throws { try base.write(data, key: self.key(key)) }
    func remove(_ key: String) throws { try base.remove(self.key(key)) }
}

/// The gate checks Mirsa's existing owner-device capability only. Apple credentials,
/// cookies, SAP exchange, searches and downloads never pass through that gate.
actor MirsaStoreOnDeviceClient {
    typealias Gate = () async -> Bool
    private let historyGate: () async throws -> Void
    private let gate: Gate
    private let stateGate: (() async -> MirsaStoreGateState)?
    struct SavedAccount: Identifiable, Sendable, Equatable {
        let id: String
        let account: MirsaStoreAccount
    }
    private struct Registry: Codable {
        var ids: [String]
        var selected: String?
    }
    private let vault: any MirsaStoreVault
    private let factory: (String) -> MirsaStoreClient
    private var clients: [String: MirsaStoreClient] = [:]
    private var registry: Registry?
    private var switching = false
    private var pendingLoginID: String?
    private var generation: UInt64 = 0
    init(local: MirsaStoreClient? = nil, gate: @escaping Gate,
         stateGate: (() async -> MirsaStoreGateState)? = nil,
         historyGate: (() async throws -> Void)? = nil,
         vault: any MirsaStoreVault = MirsaStoreKeychain(),
         factory: ((String) -> MirsaStoreClient)? = nil) {
        self.vault = vault
        self.factory = factory ?? { id in
            MirsaStoreClient(vault: MirsaStoreAccountVault(base: vault, id: id))
        }
        if let local {
            clients["legacy"] = local
            // A supplied client is the legacy context (also keeps offline test injection independent of Keychain).
            registry = Registry(ids: ["legacy"], selected: "legacy")
        }
        self.gate = gate
        self.stateGate = stateGate
        self.historyGate = historyGate ?? {
            guard await gate() else { throw MirsaStoreServerError(code: "staging_denied") }
        }
    }
    private func loadRegistry() throws -> Registry {
        if let registry { return registry }
        var value: Registry
        if let bytes = try vault.read("native.accounts.registry") {
            value = try JSONDecoder().decode(Registry.self, from: bytes)
            guard Set(value.ids).count == value.ids.count,
                  value.ids.allSatisfy({ $0 == "legacy" || UUID(uuidString: $0) != nil }) else {
                throw MirsaStoreError.invalidInput
            }
        } else {
            // Keep the original native keys in place. No copy/delete window and no relogin.
            value = Registry(ids: ["legacy"], selected: "legacy")
        }
        if let selected = value.selected, !value.ids.contains(selected) { value.selected = nil }
        registry = value
        return value
    }
    private func saveRegistry(_ value: Registry) throws {
        try vault.write(try JSONEncoder().encode(value), key: "native.accounts.registry")
        registry = value
    }
    private func selectedClient(expectedAccountID: String? = nil) throws -> MirsaStoreClient {
        guard !switching else { throw MirsaStoreError.busy }
        let id = try loadRegistry().selected
        guard expectedAccountID == nil || expectedAccountID == id else {
            throw MirsaStoreError.operationCancelled
        }
        guard let id else { throw MirsaStoreError.signedOut }
        return client(id)
    }
    private func client(_ id: String) -> MirsaStoreClient {
        if let client = clients[id] { return client }
        let created = factory(id)
        clients[id] = created
        return created
    }
    private func checkSelection(_ local: MirsaStoreClient, generation run: UInt64) throws {
        guard run == generation, !switching,
              let id = try loadRegistry().selected, clients[id] === local else {
            throw MirsaStoreError.operationCancelled
        }
        try Task.checkCancellation()
    }
    func selectedAccountID() async throws -> String? {
        guard !switching else { throw MirsaStoreError.busy }
        guard let id = try loadRegistry().selected else { return nil }
        let run = generation
        let local = client(id)
        let account = try await local.currentAccount()
        try checkSelection(local, generation: run)
        if account == nil {
            var value = try loadRegistry()
            value.selected = nil
            try saveRegistry(value)
            generation &+= 1
            return nil
        }
        return id
    }
    func listAccounts() async throws -> [SavedAccount] {
        let ids = try loadRegistry().ids
        try await authorize()
        var result: [SavedAccount] = []
        for id in ids {
            if let account = try await client(id).currentAccount() {
                result.append(SavedAccount(id: id, account: account))
            }
        }
        return result
    }
    func selectAccount(id: String) async throws {
        guard !switching else { throw MirsaStoreError.busy }
        var value = try loadRegistry()
        guard value.ids.contains(id) else { throw MirsaStoreError.invalidInput }
        switching = true
        generation &+= 1
        defer { switching = false }
        if let previous = value.selected ?? pendingLoginID, previous != id {
            try await client(previous).stopDownloadsAndPurge()
        }
        // A locked or malformed saved session is not an explicit logout.
        // Resolve it before changing the persisted selection.
        let account = try await client(id).currentAccount()
        pendingLoginID = nil
        value.selected = account == nil ? nil : id
        try saveRegistry(value)
    }
    /// Removing the selected account leaves other saved sessions unselected.
    func removeAccount(id: String) async throws {
        guard !switching else { throw MirsaStoreError.busy }
        var value = try loadRegistry()
        guard value.ids.contains(id) else { throw MirsaStoreError.invalidInput }
        switching = true
        generation &+= 1
        defer { switching = false }
        if pendingLoginID == id { pendingLoginID = nil }
        if value.selected == id {
            value.selected = nil
            try saveRegistry(value)
        }
        try await client(id).signOut()
        clients.removeValue(forKey: id)
        value.ids.removeAll { $0 == id }
        try saveRegistry(value)
    }
    @discardableResult
    func beginAddAccount() async throws -> String {
        guard !switching else { throw MirsaStoreError.busy }
        var value = try loadRegistry()
        switching = true
        generation &+= 1
        defer { switching = false }
        if let previous = value.selected ?? pendingLoginID {
            try await client(previous).stopDownloadsAndPurge()
        }
        let id = UUID().uuidString
        value.ids.append(id)
        value.selected = nil
        try saveRegistry(value)
        pendingLoginID = id
        return id
    }
    private func loginContext() throws -> (String, MirsaStoreClient) {
        guard !switching else { throw MirsaStoreError.busy }
        var value = try loadRegistry()
        let id = pendingLoginID ?? value.selected ?? (value.ids == ["legacy"] ? "legacy" : UUID().uuidString)
        if !value.ids.contains(id) { value.ids.append(id); try saveRegistry(value) }
        pendingLoginID = id
        return (id, client(id))
    }
    private func checkLogin(_ id: String, generation run: UInt64) throws {
        guard run == generation, !switching, pendingLoginID == id else {
            throw MirsaStoreError.operationCancelled
        }
        try Task.checkCancellation()
    }
    private func finishLogin(_ result: MirsaStoreLogin, id: String, generation run: UInt64) throws -> MirsaStoreLogin {
        try checkLogin(id, generation: run)
        var value = try loadRegistry()
        if case .signedIn = result {
            value.selected = id
            try saveRegistry(value)
            pendingLoginID = nil
            generation &+= 1
        } else {
            value.selected = nil
            try saveRegistry(value)
        }
        return result
    }
    private func authorize() async throws {
        if let stateGate {
            let state = await stateGate()
            try Task.checkCancellation()
            switch state {
            case .authorized: return
            case .denied: throw MirsaStoreServerError(code: "staging_denied")
            case .unknown: throw MirsaStoreServerError(code: "upstream_unavailable")
            }
        }
        guard await gate() else { throw MirsaStoreServerError(code: "staging_denied") }
        try Task.checkCancellation()
    }
    func currentAccount(expectedAccountID: String? = nil) async throws -> MirsaStoreAccount? {
        let selected = try loadRegistry().selected
        guard expectedAccountID == nil || expectedAccountID == selected else {
            throw MirsaStoreError.operationCancelled
        }
        guard selected != nil else { return nil }
        let local = try selectedClient(expectedAccountID: expectedAccountID)
        let run = generation
        try await authorize()
        try checkSelection(local, generation: run)
        let account = try await local.currentAccount()
        try checkSelection(local, generation: run)
        if account == nil {
            var value = try loadRegistry()
            value.selected = nil
            try saveRegistry(value)
            generation &+= 1
        }
        return account
    }
    /// Local privacy setting. Deletion must not depend on a network capability check.
    func setRememberPassword(_ enabled: Bool) async throws {
        let (id, local) = try loginContext()
        let run = generation
        try await local.setRememberPassword(enabled)
        try checkLogin(id, generation: run)
    }
    func signIn(email: String, password: String, rememberPassword: Bool = true) async throws -> MirsaStoreLogin {
        let (id, local) = try loginContext()
        let run = generation
        try await authorize()
        try checkLogin(id, generation: run)
        let result = try await local.signIn(email: email, password: password, rememberPassword: rememberPassword)
        return try finishLogin(result, id: id, generation: run)
    }
    func verify(code: String, password: String? = nil) async throws -> MirsaStoreLogin {
        let (id, local) = try loginContext()
        let run = generation
        try await authorize()
        try checkLogin(id, generation: run)
        let result = try await local.verify(code: code, password: password)
        return try finishLogin(result, id: id, generation: run)
    }
    func search(term: String, country: String? = nil, limit: Int = 25, platform: EntityType = .iPhone) async throws -> [MirsaStoreApp] {
        let local = try selectedClient()
        let run = generation
        try await authorize()
        try checkSelection(local, generation: run)
        guard let account = try await local.currentAccount() else { throw MirsaStoreError.signedOut }
        try checkSelection(local, generation: run)
        let country = try MirsaStorePolicy.country(country ?? account.country)
        switch try StoreSearchQuery.parse(term) {
        case .name(let name):
            let result = try await local.search(term: name, country: country, limit: limit, platform: platform)
            try checkSelection(local, generation: run)
            return result
        case .appID(let id):
            // Public catalogue lookup, no Apple session headers or arbitrary URLs.
            var components = URLComponents(string: "https://itunes.apple.com/lookup")!
            components.queryItems = [URLQueryItem(name: "id", value: id),
                                     URLQueryItem(name: "country", value: country),
                                     URLQueryItem(name: "entity", value: platform.catalogEntity)]
            var request = URLRequest(url: components.url!)
            request.timeoutInterval = 30
            let (data, response) = try await URLSession.shared.data(for: request)
            try checkSelection(local, generation: run)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 2 * 1024 * 1024 else {
                throw MirsaStoreError.serviceUnavailable
            }
            struct Item: Decodable {
                let trackId: Int64; let bundleId: String; let trackName: String
                let version: String; let price: Double?; let artworkUrl100: String?
            }
            struct Reply: Decodable { let resultCount: Int; let results: [Item] }
            return try JSONDecoder().decode(Reply.self, from: data).results
                .filter { String($0.trackId) == id }.map {
                    MirsaStoreApp(id: $0.trackId, bundleID: $0.bundleId, name: $0.trackName,
                                  version: $0.version, price: $0.price, artworkURL: $0.artworkUrl100 ?? "",
                                  requestedCountry: country, platform: platform)
                }
        }
    }
    /// Public lookup only. Never changes the commerce/account storefront.
    func availableInStore(_ apps: [MirsaStoreApp], country: String, platform: EntityType = .iPhone) async throws -> Set<Int64> {
        try await authorize()
        guard !apps.isEmpty else { return [] }
        var url = URLComponents(string: "https://itunes.apple.com/lookup")!
        url.queryItems = [
            URLQueryItem(name: "id", value: apps.map { String($0.id) }.joined(separator: ",")),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "entity", value: platform.catalogEntity)
        ]
        var request = URLRequest(url: url.url!)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw MirsaStoreError.invalidInput }
        return try StoreCatalogPresence.decode(data, requested: Set(apps.map(\.id)))
    }

    func purchaseHistory() async throws -> [MirsaStorePurchase] {
        let local = try selectedClient()
        let run = generation
        do { try await historyGate(); try Task.checkCancellation() }
        catch let error as MirsaStoreServerError {
            // This is Mirsa's device gate, not an Apple/SAP failure.
            if case let .code(code) = error {
                throw PurchaseHistoryDiagnostic(stage: .setup, detail: "device authorization unavailable (" + code + ")")
            }
            throw error
        } catch is CancellationError { throw CancellationError() }
        catch let error as URLError {
            throw PurchaseHistoryDiagnostic(stage: .setup, detail: "device authorization network (URLError " + String(error.code.rawValue) + ")")
        } catch {
            throw PurchaseHistoryDiagnostic(stage: .setup, detail: "device authorization unavailable; invalid capability response or local identity")
        }
        try checkSelection(local, generation: run)
        let result = try await local.purchaseHistory()
        try checkSelection(local, generation: run)
        return result
    }

    func acquireFreeApp(_ app: MirsaStoreApp, expectedAccountID: String? = nil) async throws {
        let local = try selectedClient(expectedAccountID: expectedAccountID)
        let run = generation
        try await authorize()
        try checkSelection(local, generation: run)
        try await local.acquireFreeApp(app)
        try checkSelection(local, generation: run)
    }
    private func handleDownloadFailure(_ error: Error, local: MirsaStoreClient, generation run: UInt64) throws -> Never {
        // A late response must never clear a newer selection or its challenge.
        try checkSelection(local, generation: run)
        if let session = error as? MirsaStoreSessionError,
           session == .verificationRequired || session == .sessionExpired {
            // Preserve the selected account and durable credentials. The error
            // requests authentication, not deletion or a registry logout.
            pendingLoginID = session == .verificationRequired ? try loadRegistry().selected : nil
        }
        throw error
    }
    func acquireFreeAppAndDownload(_ app: MirsaStoreApp, externalVersionID: String? = nil, expectedAccountID: String? = nil) async throws -> URL {
        let local = try selectedClient(expectedAccountID: expectedAccountID)
        let run = generation
        try await authorize()
        try checkSelection(local, generation: run)
        guard try selectedClient(expectedAccountID: expectedAccountID) === local else {
            throw MirsaStoreError.operationCancelled
        }
        do {
            let result = try await local.acquireFreeAppAndDownload(app, externalVersionID: externalVersionID)
            try checkSelection(local, generation: run)
            return result
        } catch {
            try handleDownloadFailure(error, local: local, generation: run)
        }
    }
    func freeAppForRecovery(_ app: MirsaStoreApp, expectedAccountID: String? = nil) async throws -> MirsaStoreApp {
        let local = try selectedClient(expectedAccountID: expectedAccountID)
        let run = generation
        try await authorize()
        try checkSelection(local, generation: run)
        let result = try await local.freeAppForRecovery(app)
        try checkSelection(local, generation: run)
        return result
    }
    func availableVersions(_ app: MirsaStoreApp, expectedAccountID: String? = nil) async throws -> [String] {
        let local = try selectedClient(expectedAccountID: expectedAccountID)
        let run = generation
        try await authorize()
        try checkSelection(local, generation: run)
        let result = try await local.availableVersions(app)
        try checkSelection(local, generation: run)
        return result
    }
    func versionMetadata(_ app: MirsaStoreApp, externalVersionIDs ids: [String], expectedAccountID: String? = nil) async throws -> [MirsaStoreServerClient.VersionMetadata] {
        let local = try selectedClient(expectedAccountID: expectedAccountID)
        let run = generation
        try await authorize()
        try checkSelection(local, generation: run)
        let result = try await local.versionMetadata(app, externalVersionIDs: ids)
        try checkSelection(local, generation: run)
        return result
    }
    func downloadOwnedApp(_ app: MirsaStoreApp, externalVersionID: String? = nil, expectedAccountID: String? = nil) async throws -> URL {
        let local = try selectedClient(expectedAccountID: expectedAccountID)
        let run = generation
        try await authorize()
        try checkSelection(local, generation: run)
        guard try selectedClient(expectedAccountID: expectedAccountID) === local else {
            throw MirsaStoreError.operationCancelled
        }
        do {
            let result = try await local.downloadOwnedApp(app, externalVersionID: externalVersionID)
            try checkSelection(local, generation: run)
            return result
        } catch {
            try handleDownloadFailure(error, local: local, generation: run)
        }
    }
    func cancelVerification() async throws {
        guard !switching else { throw MirsaStoreError.busy }
        let selected = try loadRegistry().selected
        if let id = pendingLoginID ?? selected {
            await client(id).cancelVerification()
        }
        pendingLoginID = nil
    }
    func signOut() async throws {
        guard !switching else { throw MirsaStoreError.busy }
        var value = try loadRegistry()
        let id = pendingLoginID ?? value.selected
        switching = true
        generation &+= 1
        defer { switching = false }
        pendingLoginID = nil
        value.selected = nil
        try saveRegistry(value)
        if let id { try await client(id).signOut() }
    }
}
