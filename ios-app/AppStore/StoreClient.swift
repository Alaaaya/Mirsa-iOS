import Foundation
import Security
@preconcurrency import ApplePackage

/// Own-account only. All Apple traffic is on-device; no Mirsa backend is involved.
actor MirsaStoreClient {
    static let shared = MirsaStoreClient()
    private let vault: any MirsaStoreVault
    private let engine: any MirsaStoreEngine
    private let packages: any MirsaStorePackages
    private var machineGUID = ""
    private var liveAccount: Account?
    private var cookiesSavedAt = Date.distantPast
    private let defaults: UserDefaults
    private let pause: @Sendable (UInt64) async throws -> Void
    private struct SavedLogin: Codable {
        let email: String
        let password: String
        let accountID: String
    }
    private var rememberPassword = true
    private var authenticationRequired = false
    private var prepared = false
    private var busy = false
    private var invalidating = false
    private var activeDownload: Task<URL, Error>?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var generation: UInt64 = 0
    private struct Challenge {
        let session: any MirsaStoreAuthentication
        let email: String
        // Memory-only, discarded with this five-minute challenge. Never persisted.
        let password: String
        let expectedAccountID: String?
        let existingAccount: Account?
        var submittedCodes: Set<String> = []
        let id: UUID
        let expires: Date
        var attempts: Int
    }
    private var challenge: Challenge?

    init(vault: any MirsaStoreVault = MirsaStoreKeychain(),
         engine: any MirsaStoreEngine = ApplePackageStoreEngine(),
         packages: any MirsaStorePackages = AppleStorePackages(),
         defaults: UserDefaults = .standard,
         pause: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) {
        self.vault = vault; self.engine = engine; self.packages = packages
        self.defaults = defaults; self.pause = pause
    }

    func currentAccount() throws -> MirsaStoreAccount? {
        try prepare()
        guard !authenticationRequired else { throw MirsaStoreSessionError.sessionExpired }
        return try loadAccount().map(summary)
    }

    func search(term: String, country: String, limit: Int = 25, platform: EntityType = .iPhone) async throws -> [MirsaStoreApp] {
        let run = try await beginQueued()
        defer { finishOperation() }
        let country = try MirsaStorePolicy.country(country)
        guard Configuration.storeId(for: country) != nil, !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              term.utf8.count <= 256 else { throw MirsaStoreError.invalidInput }
        do {
            let apps = try await engine.search(term: term, country: country, limit: min(50, max(1, limit)), platform: platform)
            try check(run)
            return apps.map { MirsaStoreApp($0, requestedCountry: country) }
        } catch { throw safe(error) }
    }

    /// Opting out takes effect even during a pending verification challenge.
    func setRememberPassword(_ enabled: Bool) throws {
        rememberPassword = enabled
        if !enabled {
            try vault.remove("reauth")
            // Strip any credential saved by an older session format too.
            if let owner = try loadAccount(), !owner.password.isEmpty { try persist(owner) }
        }
    }

    func signIn(email: String, password: String, rememberPassword: Bool = true) async throws -> MirsaStoreLogin {
        try setRememberPassword(rememberPassword)
        let run = try begin()
        defer { finishOperation() }
        challenge = nil
        try vault.remove("challenge")
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, email.utf8.count <= 254, !password.isEmpty,
              password.utf8.count <= 1024 else { throw MirsaStoreError.invalidInput }
        do {
            let session = try await engine.authentication()
            try check(run)
            let id = UUID()
            challenge = Challenge(session: session, email: email, password: password, expectedAccountID: nil, existingAccount: try loadAccount(), id: id,
                                  expires: Date().addingTimeInterval(300), attempts: 0)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000_000)
                await self?.expireChallenge(id)
            }
            return try await authenticate(code: "", run: run)
        } catch {
            try check(run)
            if let auth = error as? AuthenticationError, case .verificationCodeRequired = auth {
                return .verificationRequired
            }
            challenge = nil
            try? vault.remove("challenge")
            throw safe(error)
        }
    }

    /// Retains the *same* SAP signer, routing and cookies for a bounded 2FA continuation.
    func verify(code: String, password: String? = nil) async throws -> MirsaStoreLogin {
        let run = try begin()
        defer { finishOperation() }
        guard var pending = challenge, pending.expires > Date(), pending.attempts < 3 else {
            challenge = nil
            try vault.remove("challenge")
            throw MirsaStoreError.signedOut
        }
        guard let code = MirsaStoreCode.valid(code) else { throw MirsaStoreError.invalidVerificationCode }
        // The UI submits only the code. The original password stays in this short-lived,
        // memory-only challenge. Successful sign-in saves a separate Keychain credential only if enabled.
        if let password, password != pending.password { throw MirsaStoreError.verificationPasswordChanged }
        guard !pending.submittedCodes.contains(code) else { throw MirsaStoreError.duplicateVerificationCode }
        pending.attempts += 1
        pending.submittedCodes.insert(code)
        challenge = pending
        do { return try await authenticate(code: code, run: run) }
        catch {
            // Keep the same session for a corrected code, but never beyond three submissions.
            let diagnostic = safe(error) as? MirsaStoreAuthDiagnostic
            if diagnostic?.appleCode == "5020" || (challenge?.attempts ?? 3) >= 3 {
                challenge = nil
                try? vault.remove("challenge")
            }
            throw safe(error)
        }
    }

    /// Invalidates suspended work synchronously, including safe(error) inside that work.
    /// Never wait for our own commerce reservation from this internal path.
    private func invalidateSession() {
        generation &+= 1
        challenge = nil
        activeDownload?.cancel()
        packages.cancel()
    }

    /// Account switching preserves the session, but terminates writers before deleting partials.
    func stopDownloadsAndPurge() async throws {
        guard !invalidating else { throw MirsaStoreError.busy }
        invalidating = true
        defer { invalidating = false }
        let hadDownload = activeDownload != nil
        invalidateSession()
        if hadDownload && busy {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
        StoreResumeStore.clearAll()
    }

    func cancelVerification() {
        challenge = nil
        try? vault.remove("challenge")
    }

    func signOut() async throws {
        try await stopDownloadsAndPurge()
        try removeSession()
    }

    private func removeSession() throws {
        // Keep the stable machine identifier; deleting it on each logout changes identity.
        liveAccount = nil
        authenticationRequired = false
        try vault.remove("authenticationRequired")
        var deletionError: Error?
        do { try vault.remove("reauth") } catch { deletionError = error }
        do { try vault.remove("account") } catch { deletionError = error }
        do { try vault.remove("challenge") } catch { deletionError = deletionError ?? error }
        if let deletionError { throw deletionError }
    }

    /// Explicit free-license action only. Download never silently acquires or purchases.
    func acquireFreeApp(_ app: MirsaStoreApp) async throws {
        guard app.platform != .mac else { throw MirsaStoreError.macDownloadUnsupported }
        let run = try await beginQueued()
        defer { finishOperation() }
        var owner = try requiredAccount()
        do {
            let fresh = try await engine.lookup(bundleID: app.bundleID, country: try country(owner), platform: app.platform)
            try check(run)
            guard fresh.id == app.id else { throw MirsaStoreError.invalidPackage }
            try MirsaStorePolicy.requireFree(fresh.price)
            try await acquireFreeLicense(account: &owner, app: fresh, run: run)
            try check(run)
            try persist(owner)
        } catch {
            try check(run)
            try persist(owner)
            throw await commerceFailure(error, account: owner, app: app.software,
                                        requestedCountry: app.requestedCountry, run: run)
        }
    }

    /// Public fresh metadata in the current account store. Never acquires a licence.
    func freeAppForRecovery(_ app: MirsaStoreApp) async throws -> MirsaStoreApp {
        let run = try await beginQueued()
        defer { finishOperation() }
        let owner = try requiredAccount()
        let fresh = try await engine.lookup(bundleID: app.bundleID, country: try country(owner), platform: app.platform)
        try check(run)
        guard fresh.id == app.id, fresh.bundleID == app.bundleID else { throw MirsaStoreError.invalidPackage }
        try MirsaStorePolicy.requireFree(fresh.price)
        return MirsaStoreApp(fresh, requestedCountry: app.requestedCountry)
    }

    func availableVersions(_ app: MirsaStoreApp) async throws -> [String] {
        let run = try await beginQueued()
        defer { finishOperation() }
        var owner = try requiredAccount()
        do {
            let versions = try await engine.versions(account: &owner, app: app.software)
            try check(run)
            try persist(owner)
            return try versions.map {
                guard let version = try MirsaStorePolicy.version($0) else { throw MirsaStoreError.invalidPackage }
                return version
            }
        } catch { throw safe(error) }
    }

    private var versionNameCache: [String: MirsaStoreServerClient.VersionMetadata] = [:]

    /// Read-only metadata has its own snapshots, never the commerce reservation.
    private func versionName(_ app: MirsaStoreApp, id: String, run: UInt64) async throws -> MirsaStoreServerClient.VersionMetadata {
        try check(run)
        var owner = try requiredAccount()
        let cacheKey = String(generation) + ":" + app.platform.rawValue + ":" + String(app.id) + ":" + id
        if let cached = versionNameCache[cacheKey] { return cached }
        do {
            let name = try await engine.versionMetadata(account: &owner, app: app.software, version: id)
            try check(run)
            guard !name.isEmpty, name.utf8.count <= 128,
                  !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw MirsaStoreError.invalidPackage
            }
            let entry = MirsaStoreServerClient.VersionMetadata(externalVersionID: id, status: "ready", version: name)
            versionNameCache[cacheKey] = entry
            return entry
        } catch {
            try check(run)
            return .init(externalVersionID: id, status: "unavailable", version: nil)
        }
    }

    func versionMetadata(_ app: MirsaStoreApp, externalVersionIDs: [String]) async throws -> [MirsaStoreServerClient.VersionMetadata] {
        guard !externalVersionIDs.isEmpty, externalVersionIDs.count <= 20,
              Set(externalVersionIDs).count == externalVersionIDs.count,
              externalVersionIDs.allSatisfy(MirsaStoreServerClient.numericVersion) else { throw MirsaStoreError.invalidInput }
        try prepare()
        let run = generation
        try check(run)
        let ids = externalVersionIDs
        var entries: [MirsaStoreServerClient.VersionMetadata] = []
        // Bound active requests to six; each child owns an independent account copy.
        try await withThrowingTaskGroup(of: MirsaStoreServerClient.VersionMetadata.self) { group in
            var cursor = 0
            for _ in 0..<min(6, ids.count) {
                let id = ids[cursor]; cursor += 1
                group.addTask { try await self.versionName(app, id: id, run: run) }
            }
            while let entry = try await group.next() {
                try check(run)
                entries.append(entry)
                if cursor < ids.count {
                    let id = ids[cursor]; cursor += 1
                    group.addTask { try await self.versionName(app, id: id, run: run) }
                }
            }
        }
        return entries
    }

    /// One explicit free Get action, one serial reservation and the SAME mutated account.
    /// Never called by a background download or for a paid/unknown-price app.
    func acquireFreeAppAndDownload(_ app: MirsaStoreApp, externalVersionID: String? = nil) async throws -> URL {
        guard app.platform != .mac else { throw MirsaStoreError.macDownloadUnsupported }
        let run = try await beginQueued()
        defer { finishOperation() }
        var owner = try requiredAccount()
        let version = try MirsaStorePolicy.version(externalVersionID)
        var completed: URL?
        do {
            let fresh = try await engine.lookup(bundleID: app.bundleID, country: try country(owner), platform: app.platform)
            try check(run)
            guard fresh.id == app.id, fresh.bundleID == app.bundleID else { throw MirsaStoreError.invalidPackage }
            try MirsaStorePolicy.requireFree(fresh.price)
            let output = try await recoveredManifest(account: &owner, app: fresh, version: version,
                                                     run: run, allowLicenseAcquisition: true)
            try check(run)
            try validate(output: output, app: app, version: version)
            try persist(owner)
            let url = try await fetchPackage(output: output, bundleID: app.bundleID, account: owner.email)
            completed = url
            try check(run)
            return url
        } catch {
            if let completed { MirsaManagedTmp.end(completed.deletingLastPathComponent()) }
            // Refresh may deliberately invalidate this generation. Never restore its old account.
            if let session = error as? MirsaStoreSessionError { throw session }
            try check(run)
            try persist(owner)
            throw await commerceFailure(error, account: owner, app: app.software,
                                        requestedCountry: app.requestedCountry, run: run)
        }
    }

    /// Returns a local encrypted IPA with the account's original SINF, not a decrypted/re-signed app.
    /// Caller may hand this URL to the local importer. No automatic install or sharing.
    func downloadOwnedApp(_ app: MirsaStoreApp, externalVersionID: String? = nil) async throws -> URL {
        guard app.platform != .mac else { throw MirsaStoreError.macDownloadUnsupported }
        let run = try await beginQueued()
        defer { finishOperation() }
        var owner = try requiredAccount()
        let version = try MirsaStorePolicy.version(externalVersionID)
        var completed: URL?
        do {
            let fresh = try await engine.lookup(bundleID: app.bundleID, country: try country(owner), platform: app.platform)
            try check(run)
            guard fresh.id == app.id else { throw MirsaStoreError.invalidPackage }
            let output = try await recoveredManifest(account: &owner, app: fresh, version: version, run: run, allowLicenseAcquisition: false)
            try check(run)
            try validate(output: output, app: app, version: version)
            try persist(owner)
            let url = try await fetchPackage(output: output, bundleID: app.bundleID, account: owner.email)
            completed = url
            try check(run)
            return url
        } catch {
            if let completed { MirsaManagedTmp.end(completed.deletingLastPathComponent()) }
            // Refresh may deliberately invalidate this generation. Never restore its old account.
            if let session = error as? MirsaStoreSessionError { throw session }
            try check(run)
            try persist(owner)
            throw await commerceFailure(error, account: owner, app: app.software,
                                        requestedCountry: app.requestedCountry, run: run)
        }
    }

    /// The commerce reservation is held across refresh and every retry.
    private func recoveredManifest(account: inout Account, app: Software, version: String?,
                                   run: UInt64, allowLicenseAcquisition: Bool) async throws -> DownloadOutput {
        var purchased = false
        var refreshed = false
        var propagation = 0
        let delays: [UInt64] = [800_000_000, 1_500_000_000, 2_500_000_000]
        while true {
            try check(run)
            do {
                let result = try await engine.manifest(account: &account, app: app, version: version)
                try check(run)
                try flushCookies(account)
                return result
            } catch {
                try check(run)
                try flushCookies(account)
                if let failure = error as? StoreProductDiagnostic {
                    if failure.requiresImmediateReauthentication { throw try endExpiredSession() }
                    if failure.isSessionExpired {
                        guard !refreshed else { throw try endExpiredSession() }
                        refreshed = true
                        try await renewSignIn(account: &account, run: run)
                        continue
                    }
                }
                if !purchased, allowLicenseAcquisition, Self.licenceMissing(error) {
                    // Only an explicit free Get permits acquisition; owned downloads never buy.
                    try MirsaStorePolicy.requireFree(app.price)
                    do { try await acquireFreeLicense(account: &account, app: app, run: run) }
                    catch { try check(run); try persist(account); throw error }
                    try check(run)
                    try flushCookies(account)
                    purchased = true
                    continue
                }
                if purchased, Self.licenceMissing(error), propagation < delays.count {
                    let delay = delays[propagation]
                    propagation += 1
                    try await pause(delay)
                    try check(run)
                    continue
                }
                throw error
            }
        }
    }

    /// Only the already-authorized free Get uses this path. Owned downloads never acquire.
    private func acquireFreeLicense(account: inout Account, app: Software, run: UInt64) async throws {
        do { try await engine.acquire(account: &account, app: app) }
        catch {
            let original = error
            try check(run)
            guard let diagnostic = original as? StoreProductDiagnostic,
                  Self.purchaseNeedsPassword(diagnostic), rememberPassword else { throw original }
            // A missing/locked vault returns the existing manual confirmation, not session invalidation.
            do {
                guard let bytes = try vault.read("reauth"),
                      let saved = try? JSONDecoder().decode(SavedLogin.self, from: bytes),
                      saved.accountID == account.directoryServicesIdentifier,
                      saved.email == account.email, !saved.password.isEmpty else { throw original }
            } catch { throw original }
            try await renewSignIn(account: &account, run: run)
            try check(run)
            // Exactly one retry for the same account, app and explicit free Get.
            try await engine.acquire(account: &account, app: app)
            try check(run)
        }
    }

    private func renewSignIn(account: inout Account, run: UInt64) async throws {
        guard rememberPassword, let bytes = try vault.read("reauth"),
              let saved = try? JSONDecoder().decode(SavedLogin.self, from: bytes),
              saved.accountID == account.directoryServicesIdentifier,
              saved.email == account.email, !saved.password.isEmpty else { throw try endExpiredSession() }
        MirsaStoreReauthentication.report?()
        do {
            let session = try await engine.authentication()
            try check(run)
            let id = UUID()
            challenge = Challenge(session: session, email: saved.email, password: saved.password,
                                  expectedAccountID: saved.accountID, existingAccount: account, id: id,
                                  expires: Date().addingTimeInterval(300), attempts: 0)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000_000)
                await self?.expireChallenge(id)
            }
            _ = try await authenticate(code: "", run: run)
            try check(run)
            account = try requiredAccount()
        } catch {
            try check(run)
            if let auth = error as? AuthenticationError, case .verificationCodeRequired = auth {
                // Keep only the bounded in-memory challenge so the code screen can continue it.
                try markAuthenticationRequired()
                throw MirsaStoreSessionError.verificationRequired
            }
            // Authentication transport/setup errors are not proof of token rejection.
            // Preserve both records and report the actual recoverable failure.
            throw safe(error)
        }
    }

    private func endExpiredSession() throws -> MirsaStoreSessionError {
        invalidateSession()
        StoreResumeStore.clearAll()
        try markAuthenticationRequired()
        return .sessionExpired
    }

    private func markAuthenticationRequired() throws {
        // Persist the rejection across termination. Keep the original account and
        // remembered credential intact; only an explicit sign-out removes them.
        authenticationRequired = true
        try vault.write(Data([1]), key: "authenticationRequired")
    }

    private func flushCookies(_ owner: Account) throws {
        liveAccount = owner
        if Date().timeIntervalSince(cookiesSavedAt) > 60 { try persist(owner) }
    }

    private func fetchPackage(output: DownloadOutput, bundleID: String, account: String) async throws -> URL {
        let packages = self.packages
        let task = Task {
            try await StoreResumeContext.$account.withValue(account) {
                try Task.checkCancellation()
                return try await packages.fetch(output: output, bundleID: bundleID)
            }
        }
        activeDownload = task
        defer { activeDownload = nil }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    private func finishOperation() {
        busy = false
        let waiters = idleWaiters; idleWaiters = []
        waiters.forEach { $0.resume() }
    }

    private func authenticate(code: String, run: UInt64) async throws -> MirsaStoreLogin {
        guard let pending = challenge else { throw MirsaStoreError.signedOut }
        let owner = try await pending.session.authenticate(email: pending.email, password: pending.password, code: code, existingAccount: pending.existingAccount)
        try check(run)
        guard challenge?.id == pending.id, pending.expires > Date() else {
            throw MirsaStoreError.operationCancelled
        }
        guard pending.expectedAccountID == nil || pending.expectedAccountID == owner.directoryServicesIdentifier else {
            throw MirsaStoreError.operationCancelled
        }
        let result = try summary(owner)
        if rememberPassword {
            let saved = SavedLogin(email: owner.email, password: pending.password, accountID: owner.directoryServicesIdentifier)
            try vault.write(try JSONEncoder().encode(saved), key: "reauth")
        } else {
            try vault.remove("reauth")
        }
        try persist(owner)
        try vault.remove("authenticationRequired")
        authenticationRequired = false
        challenge = nil
        try vault.remove("challenge")
        return .signedIn(result)
    }

    private func expireChallenge(_ id: UUID) {
        guard challenge?.id == id else { return }
        challenge = nil
        try? vault.remove("challenge")
    }

    private func prepare() throws {
        guard !prepared else { return }
        let guid: String
        let previous = try vault.read("machine").flatMap { String(data: $0, encoding: .utf8) }
        let stored = previous ?? defaults.string(forKey: "Mirsa.storeGUID")
        if let saved = stored?.uppercased(), saved.utf8.count == 12,
           saved.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) {
            guid = saved
        } else {
            var random = [UInt8](repeating: 0, count: 6)
            guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
                throw MirsaStoreError.serviceUnavailable
            }
            guid = random.map { String(format: "%02X", $0) }.joined()
        }
        try vault.write(Data(guid.utf8), key: "machine")
        defaults.set(guid, forKey: "Mirsa.storeGUID")
        try vault.remove("challenge")
        if let account = try loadAccount(), !account.password.isEmpty {
            // Never opt a legacy password into remembered credentials implicitly.
            try persist(account)
        }
        authenticationRequired = try vault.read("authenticationRequired") != nil
        machineGUID = guid
        engine.configure(guid: guid)
        prepared = true
    }
    /// Wait without owning a reservation. Cancellation/logout cannot release another task's lock.
    private func beginQueued() async throws -> UInt64 {
        let expectedGeneration = generation
        while busy {
            try check(expectedGeneration)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try check(expectedGeneration)
        return try begin()
    }
    private func begin() throws -> UInt64 {
        guard !busy, !invalidating else { throw MirsaStoreError.busy }
        try prepare()
        busy = true
        return generation
    }
    private func check(_ run: UInt64) throws {
        guard run == generation, !Task.isCancelled else { throw MirsaStoreError.operationCancelled }
    }
    func purchaseHistory() async throws -> [MirsaStorePurchase] {
        try Task.checkCancellation()
        // Tabs remain mounted and metadata/search may still own the commerce
        // reservation. History is read-only: wait without cancelling that work.
        // Capture generation BEFORE suspending so logout cannot cross this wait.
        let expectedGeneration = generation
        let deadline = Date().addingTimeInterval(60)
        while busy {
            try check(expectedGeneration)
            guard Date() < deadline else {
                throw PurchaseHistoryDiagnostic(stage: .setup, detail: "waiting for active App Store operation timed out")
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try check(expectedGeneration)
        let run: UInt64
        do { run = try begin() }
        catch MirsaStoreError.keychain {
            throw PurchaseHistoryDiagnostic(stage: .setup, detail: "account Keychain unavailable; unlock device")
        } catch is DecodingError {
            throw PurchaseHistoryDiagnostic(stage: .setup, detail: "invalid saved account record")
        }
        defer { finishOperation() }
        let owner: Account
        do { owner = try requiredAccount() }
        catch MirsaStoreError.signedOut {
            throw PurchaseHistoryDiagnostic(stage: .setup, detail: "missing account session; sign in from Account tab")
        } catch MirsaStoreError.keychain {
            throw PurchaseHistoryDiagnostic(stage: .setup, detail: "account Keychain unavailable; unlock device")
        } catch is DecodingError {
            throw PurchaseHistoryDiagnostic(stage: .setup, detail: "invalid saved account record")
        }
        // History also initializes ApplePackage TLS/SAP. Hold the same GUID lease
        // as commerce before any factory can read the process-global identity.
        let historyGUID = machineGUID
        let result = try await MirsaStoreGUIDLease.shared.run(guid: historyGUID) {
            try await MirsaStorePurchaseHistory.fetch(owner: owner, guid: historyGUID)
        }
        try check(run)
        guard try requiredAccount().directoryServicesIdentifier == owner.directoryServicesIdentifier else {
            throw MirsaStoreError.operationCancelled
        }
        return result
    }

    private func loadAccount() throws -> Account? {
        if let liveAccount { return liveAccount }
        guard let data = try vault.read("account") else { return nil }
        let owner = try JSONDecoder().decode(Account.self, from: data)
        guard
              !owner.email.isEmpty, !owner.passwordToken.isEmpty,
              !owner.directoryServicesIdentifier.isEmpty,
              owner.directoryServicesIdentifier.utf8.allSatisfy({ (48...57).contains($0) }) else { throw MirsaStoreError.invalidInput }
        liveAccount = owner
        return owner
    }
    private func requiredAccount() throws -> Account {
        guard !authenticationRequired else { throw MirsaStoreSessionError.sessionExpired }
        guard let account = try loadAccount() else { throw MirsaStoreError.signedOut }
        return account
    }
    private func country(_ owner: Account) throws -> String {
        guard let value = Configuration.countryCode(for: owner.store) else { throw MirsaStoreError.invalidInput }
        return value
    }
    private func summary(_ owner: Account) throws -> MirsaStoreAccount {
        MirsaStoreAccount(email: owner.email, country: try country(owner), name: [owner.firstName, owner.lastName].filter { !$0.isEmpty }.joined(separator: " "))
    }
    private func persist(_ owner: Account) throws {
        var session = owner
        session.password = ""
        try vault.write(try JSONEncoder().encode(session), key: "account")
        liveAccount = session
        cookiesSavedAt = Date()
    }
    private func validate(output: DownloadOutput, app: MirsaStoreApp, version: String?) throws {
        guard let url = URL(string: output.downloadURL) else { throw MirsaStoreError.untrustedURL }
        try MirsaStorePolicy.downloadURL(url)
        guard !output.sinfs.isEmpty, output.sinfs.count <= 128,
              output.sinfs.allSatisfy({ !$0.sinf.isEmpty && $0.sinf.count <= 4 * 1024 * 1024 }),
              output.iTunesMetadata.count <= 2 * 1024 * 1024,
              let metadata = try PropertyListSerialization.propertyList(from: output.iTunesMetadata, format: nil) as? [String: Any],
              metadata["softwareVersionBundleId"] as? String == app.bundleID,
              metadata["itemId"].map({ String(describing: $0) }) == String(app.id),
              version == nil || metadata["softwareVersionExternalIdentifier"].map({ String(describing: $0) }) == version else {
            throw MirsaStoreError.invalidPackage
        }
    }
    /// buyProduct's "Sign In to the iTunes Store" / 2034 / 2042 reply for a new free licence:
    /// Apple wants the password re-entered for this acquisition. Download stages are not matched.
    static func licenceMissing(_ error: Error) -> Bool {
        if let diagnostic = error as? StoreProductDiagnostic { return diagnostic.requiresLicense }
        if case ApplePackageError.licenseRequired = error { return true }
        return false
    }

    static func purchaseNeedsPassword(_ diagnostic: StoreProductDiagnostic) -> Bool {
        guard diagnostic.stage.hasPrefix("licence/") else { return false }
        if diagnostic.requiresReauthentication { return true }
        let message = (diagnostic.customerMessage ?? "").lowercased()
        return message.contains("sign in") || message.contains("password")
    }

    /// Probe at most once, under the existing commerce reservation and generation fence.
    private func commerceFailure(_ error: Error, account: Account, app: Software,
                                 requestedCountry: String?, run: UInt64) async -> Error {
        guard let diagnostic = error as? StoreProductDiagnostic,
              diagnostic.commerceAction == nil,
              diagnostic.failureType == "2059" || diagnostic.failureType == "1010" else { return safe(error) }
        do {
            try check(run)
            let accountCountry = try country(account)
            if let requestedCountry, !requestedCountry.isEmpty,
               requestedCountry.uppercased() != accountCountry.uppercased() {
                return MirsaStoreCommerceError.accountRegionMismatch
            }
            let present: Bool?
            do { present = try await engine.catalogContains(app: app, country: accountCountry) }
            catch {
                try check(run)
                return MirsaStoreCommerceError.temporarilyUnavailable
            }
            try check(run)
            return MirsaStoreCommerceError.availability(accountCountry: accountCountry,
                requestedCountry: requestedCountry, catalogPresent: present)
        } catch { return safe(error) }
    }

    private func safe(_ error: Error) -> Error {
        if let commerce = error as? MirsaStoreCommerceError { return commerce }
        if let session = error as? MirsaStoreSessionError { return session }
        if let diagnostic = error as? StorefrontMetadataMissing { return diagnostic }
        if let diagnostic = error as? StoreProductDiagnostic {
            if let action = diagnostic.commerceAction {
                switch action {
                case .termsRequired: return MirsaStoreCommerceError.termsRequired
                case .accountSetupRequired: return MirsaStoreCommerceError.accountSetupRequired
                case .subscriptionRequired: return MirsaStoreCommerceError.subscriptionRequired
                }
            }
            if diagnostic.failureType == "2059" || diagnostic.failureType == "1010" {
                // Without a successful catalogue probe, region absence is unproven.
                return MirsaStoreCommerceError.temporarilyUnavailable
            }
            // A first-time free Get (buyProduct, stage "licence/…") answers with Apple's sign-in /
            // token code when Apple wants the password confirmed for a new acquisition. The session
            // is still valid (owned apps keep downloading), so it must NOT be deleted: deleting it
            // was why a signed-in user was sent back to sign in for every app they never owned.
            if Self.purchaseNeedsPassword(diagnostic) { return MirsaStorePurchaseAuthorization() }
            if diagnostic.requiresReauthentication {
                // Reject the token without deleting the saved account or credentials.
                invalidateSession()
                StoreResumeStore.clearAll()
                do { try markAuthenticationRequired() } catch { return MirsaStoreError.serviceUnavailable }
            }
            return diagnostic
        }
        if let authorization = error as? MirsaStorePurchaseAuthorization { return authorization }
        if let diagnostic = error as? MirsaStoreAuthDiagnostic { return diagnostic }
        if let diagnostic = error as? AuthenticationServiceError { return MirsaStoreAuthDiagnostic(diagnostic) }
        if let error = error as? MirsaStoreError { return error }
        if error is CancellationError { return MirsaStoreError.operationCancelled }
        if let auth = error as? AuthenticationError, case .verificationCodeRequired = auth {
            return MirsaStoreError.verificationRequired
        }
        if case ApplePackageError.licenseRequired = error { return MirsaStoreError.licenseRequired }
        // Do not surface arbitrary URL/body/account descriptions to telemetry or UI.
        return MirsaStoreError.serviceUnavailable
    }
}
