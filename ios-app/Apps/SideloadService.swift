import Foundation
import Security
import AirliftFFI

// MARK: - Keychain

/// Minimal generic-password Keychain wrapper. Everything the sideloader
/// persists (Apple ID, password, anisette state, certificate private key)
/// lives here — never in UserDefaults or on disk.
enum Keychain {
    static let service = "com.aircard.sideloader"

    /// One native item is the commit boundary for the complete login pair.
    struct Login: Codable, Equatable {
        let email: String
        let password: String
    }
    private static let loginKey = "appleid.credentials.v1"
    private static let loginLock = NSRecursiveLock()

    static var savedEmail: String? { (try? readLogin())?.email }

    static func readLogin(using security: SecurityOperations = .live) throws -> Login? {
        loginLock.lock()
        defer { loginLock.unlock() }
        if let value = try read(loginKey, using: security) {
            guard let data = value.data(using: .utf8),
                  let login = try? JSONDecoder().decode(Login.self, from: data),
                  !login.email.isEmpty, !login.password.isEmpty else {
                // Never fall back to stale legacy credentials after a failed committed-record read.
                throw failure("decode", loginKey, errSecDecode)
            }
            return login
        }
        // Read-only compatibility for existing installations. Retain legacy items on migration.
        guard let email = try read("appleid.email", using: security),
              let password = try read("appleid.password", using: security),
              !email.isEmpty, !password.isEmpty else { return nil }
        return Login(email: email, password: password)
    }

    static func writeLogin(email: String, password: String, using security: SecurityOperations = .live) throws {
        loginLock.lock()
        defer { loginLock.unlock() }
        guard !email.isEmpty, !password.isEmpty else { throw failure("encode", loginKey, errSecParam) }
        let data = try JSONEncoder().encode(Login(email: email, password: password))
        guard let encoded = String(data: data, encoding: .utf8) else { throw failure("encode", loginKey, errSecDecode) }
        // SecItemUpdate (or Add) atomically commits both fields. No rollback writes or deletions.
        try write(loginKey, encoded, using: security)
    }

    struct Failure: LocalizedError {
        let operation: String
        let status: OSStatus
        var errorDescription: String? { "Saved sign-in storage failed (\(operation), OSStatus \(status)). Your saved data was not deleted." }
    }

    /// Injectable native boundary. Tests never touch the device's real Keychain.
    struct SecurityOperations {
        var copy: (CFDictionary, UnsafeMutablePointer<AnyObject?>) -> OSStatus
        var update: (CFDictionary, CFDictionary) -> OSStatus
        var add: (CFDictionary) -> OSStatus
        static let live = SecurityOperations(
            copy: { SecItemCopyMatching($0, $1) },
            update: { SecItemUpdate($0, $1) },
            add: { SecItemAdd($0, nil) })
    }

    private static func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: key]
    }

    private static func failure(_ operation: String, _ key: String, _ status: OSStatus) -> Failure {
        let category: String
        switch key {
        case "appleid.email": category = "appleEmail"
        case "appleid.password": category = "applePassword"
        case loginKey: category = "appleCredentials"
        default: category = key.hasPrefix("kv.") ? "sdkStorage" : "other"
        }
        // Fixed categories and numeric statuses only. Never include keys or values.
        print("[mirsa-session] operation=\(operation) category=\(category) OSStatus=\(status)")
        return Failure(operation: operation, status: status)
    }

    static func read(_ key: String, using security: SecurityOperations = .live) throws -> String? {
        var query = base(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var output: AnyObject?
        let status = security.copy(query as CFDictionary, &output)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw failure("read", key, status) }
        guard let data = output as? Data, let value = String(data: data, encoding: .utf8) else {
            throw failure("decode", key, errSecDecode)
        }
        return value
    }

    static func get(_ key: String) -> String? { try? read(key) }

    static func write(_ key: String, _ value: String?, using security: SecurityOperations = .live) throws {
        // Only explicit signOut() may erase credentials. Preserve old bytes on every failure.
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return }
        let query = base(key)
        // Existing items keep their accessibility and group. Do not migrate attributes while updating a value.
        let changes: [String: Any] = [kSecValueData as String: data]
        var status = security.update(query as CFDictionary, changes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw failure("update", key, status) }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        status = security.add(add as CFDictionary)
        if status == errSecDuplicateItem {
            // Another writer created it between update and add. Retry once, never delete or loop.
            status = security.update(query as CFDictionary, changes as CFDictionary)
            guard status == errSecSuccess else { throw failure("update-after-duplicate", key, status) }
        } else if status != errSecSuccess { throw failure("add", key, status) }
    }

    static func set(_ key: String, _ value: String?) { try? write(key, value) }

    /// Every item this app keeps (Apple ID login, signing key, session), for
    /// handing over from Mirsa Setup to the Mirsa it installs.
    static func exportAll() -> [String: String] {
        loginLock.lock()
        defer { loginLock.unlock() }
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let items = out as? [[String: Any]] else { return [:] }
        var d: [String: String] = [:]
        for it in items {
            if let k = it[kSecAttrAccount as String] as? String,
               let v = it[kSecValueData as String] as? Data,
               let sv = String(data: v, encoding: .utf8) { d[k] = sv }
        }
        if let encoded = d[loginKey] {
            guard let data = encoded.data(using: .utf8),
                  let login = try? JSONDecoder().decode(Login.self, from: data),
                  !login.email.isEmpty, !login.password.isEmpty else { return [:] }
            // Older recipients still see a coherent pair, never the stale migration source.
            d["appleid.email"] = login.email
            d["appleid.password"] = login.password
        }
        return d
    }

    static func importAll(_ d: [String: String], using security: SecurityOperations = .live) throws {
        loginLock.lock()
        defer { loginLock.unlock() }
        let login: Login?
        if let encoded = d[loginKey] {
            guard let data = encoded.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(Login.self, from: data),
                  !decoded.email.isEmpty, !decoded.password.isEmpty else {
                throw failure("decode", loginKey, errSecDecode)
            }
            login = decoded
        } else if let email = d["appleid.email"], let password = d["appleid.password"],
                  !email.isEmpty, !password.isEmpty {
            login = Login(email: email, password: password)
        } else if d["appleid.email"] != nil || d["appleid.password"] != nil {
            throw failure("decode", loginKey, errSecDecode)
        } else { login = nil }
        for (key, value) in d where key != loginKey && key != "appleid.email" && key != "appleid.password" {
            try write(key, value, using: security)
        }
        if let login { try writeLogin(email: login.email, password: login.password, using: security) }
    }

    static func wipe() {
        loginLock.lock()
        defer { loginLock.unlock() }
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        SecItemDelete(q as CFDictionary)
    }
}

// MARK: - Prompts coming from Rust

/// A question Rust needs answered by the user while it is blocked
/// (2FA code, or which certificate to revoke when the account is at its limit).
struct SideloadPrompt: Identifiable {
    enum Kind { case twoFactor, maxCerts }
    struct Cert: Identifiable, Hashable { let name: String; let machine: String; let serial: String; var id: String { serial } }
    struct Phone: Identifiable, Hashable { let id: Int; let number: String }

    let id = UUID()
    let kind: Kind
    let sms: Bool
    let lastError: String?
    let phones: [Phone]
    let certs: [Cert]
}

/// Bridges a blocking Rust callback to a SwiftUI sheet.
final class PromptBridge {
    static let shared = PromptBridge()
    var present: ((SideloadPrompt) -> Void)?
    private var answer: String?
    private let sema = DispatchSemaphore(value: 0)

    /// Called on a Rust worker thread. Blocks until `respond` is called.
    func ask(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let kind: SideloadPrompt.Kind = (obj["kind"] as? String) == "max_certs" ? .maxCerts : .twoFactor
        let phones = ((obj["numbers"] as? [[String: Any]]) ?? []).compactMap { n -> SideloadPrompt.Phone? in
            guard let id = n["id"] as? Int else { return nil }
            return .init(id: id, number: n["numberWithDialCode"] as? String ?? "")
        }
        let certs = ((obj["certs"] as? [[String: Any]]) ?? []).map {
            SideloadPrompt.Cert(name: $0["name"] as? String ?? "", machine: $0["machine_name"] as? String ?? "", serial: $0["serial"] as? String ?? "")
        }
        let prompt = SideloadPrompt(kind: kind, sms: obj["sms"] as? Bool ?? false,
                                    lastError: obj["lastError"] as? String,
                                    phones: phones, certs: certs)
        answer = nil
        DispatchQueue.main.async { self.present?(prompt) }
        sema.wait()
        return answer
    }

    func respond(_ value: String?) {
        answer = value
        sema.signal()
    }
}

// MARK: - FFI wrapper

enum SideloadError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let m) = self {
            if let failure = DeviceConnectionFailure(m) {
                return L.t("err.device") + "\n\n" + failure.message(arabic: L.isArabic)
            }
            return InstallErrorText.sanitize(m, arabic: L.isArabic)
        }
        return nil
    }
}

/// Thin, thread-safe wrapper over the `al_sl_*` / `al_container_*` FFI.
/// Every call blocks, so call from a background queue.
enum SideloadService {
    private static let diagnosticStream = MirsaDiagnosticPrivacy.Stream()
    static func configure() {
        let store = ALKeyValueStore(
            ctx: nil,
            get: { _, key in
                guard let key, let v = Keychain.get("kv." + String(cString: key)) else { return nil }
                return strdup(v)
            },
            set: { _, key, value in
                guard let key else { return }
                let v = value.map { String(cString: $0) }
                Keychain.set("kv." + String(cString: key), v)
            }
        )
        _ = al_sl_set_storage(store)
    }

    private static func take(_ p: UnsafeMutablePointer<CChar>?) -> String? {
        guard let p else { return nil }
        defer { al_string_free(p) }
        return String(cString: p)
    }

    private static func json(_ s: String?) -> [String: Any] {
        guard let s, let d = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }

    static var isLoggedIn: Bool { al_sl_is_logged_in() == 1 }

    static func login(email: String, password: String) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let anisette = UserDefaults.standard.string(forKey: "apps.anisetteURL") ?? ""
        let rc = al_sl_login(email, password, anisette, { _, json in
            guard let json else { return nil }
            guard let a = PromptBridge.shared.ask(String(cString: json)) else { return nil }
            return strdup(a)
        }, nil, &out, &err)
        let o = take(out), e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Sign-in failed") }
        return json(o)
    }

    /// Reserve on the UI/intent owner BEFORE any await or detached work.
    /// Do not reserve again when delayed work eventually enters the bridge.
    static func beginAccountOperation() throws -> UInt64 {
        let lease = al_sl_begin_account_operation()
        guard lease != 0 else { throw SideloadError.message("Account operation unavailable") }
        return lease
    }

    static func login(email: String, password: String, activationLease: UInt64) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let anisette = UserDefaults.standard.string(forKey: "apps.anisetteURL") ?? ""
        let rc = al_sl_login_with_lease(activationLease, email, password, anisette, { _, json in
            guard let json else { return nil }
            guard let a = PromptBridge.shared.ask(String(cString: json)) else { return nil }
            return strdup(a)
        }, nil, &out, &err)
        let o = take(out), e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Sign-in failed") }
        return json(o)
    }

    /// Secret token JSON for checked Keychain persistence only. Never log or put in account dictionaries.
    static func exportDeveloperSession(activationLease: UInt64) throws -> String {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_export_developer_session_with_lease(activationLease, &out, &err)
        let result = take(out), failure = take(err)
        guard rc == 0, let result, !result.isEmpty else {
            throw SideloadError.message(failure ?? "Sign-in needed: session export unavailable")
        }
        return result
    }

    /// Blocking token-only validation. No active-session publication or Keychain writes.
    /// Receiver owns encrypted transport, foreground approval and checked persistence.
    static func validateDeveloperSession(_ stateJSON: String) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_validate_developer_session(stateJSON, { _, json in
            guard let json,
                  let answer = PromptBridge.shared.ask(String(cString: json)) else { return nil }
            return strdup(answer)
        }, nil, &out, &err)
        let result = take(out), failure = take(err)
        guard rc == 0 else {
            throw SideloadError.message(failure ?? "Sign-in needed")
        }
        return json(result)
    }

    static func validateDeveloperSession(_ stateJSON: String, activationLease: UInt64) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_validate_developer_session_with_lease(activationLease, stateJSON, { _, json in
            guard let json,
                  let answer = PromptBridge.shared.ask(String(cString: json)) else { return nil }
            return strdup(answer)
        }, nil, &out, &err)
        let result = take(out), failure = take(err)
        guard rc == 0 else {
            throw SideloadError.message(failure ?? "Sign-in needed")
        }
        return json(result)
    }

    /// Activate only a validated candidate after the receiver's checked atomic commit.
    /// No network calls, no password, no certificate creation.
    static func commitDeveloperSession(_ handle: String) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_commit_developer_session(handle, &out, &err)
        let result = take(out), failure = take(err)
        guard rc == 0 else {
            throw SideloadError.message(failure ?? "Session candidate unavailable")
        }
        return json(result)
    }

    static func discardDeveloperSession(_ handle: String) {
        al_sl_discard_developer_session(handle)
    }

    /// PairingController.pairingFilePath() is thread-safe and nonisolated, so
    /// FFI calls resolve the pairing path directly without blocking the main thread.
    private static func pairingPath() -> String {
        PairingController.pairingFilePath()
    }

    static func logout() { al_sl_logout() }

    static func logout(activationLease: UInt64) throws {
        guard al_sl_logout_with_lease(activationLease) == 0 else {
            throw SideloadError.message("Account operation superseded")
        }
    }

    static func accountInfo() throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_account_info(&out, &err)
        let o = take(out), e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Account info failed") }
        return json(o)
    }

    /// Explicit signing operation only. Restoring a session never prepares certificates.
    static func prepareSigningIdentity() throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_prepare_signing_identity(&out, &err)
        let o = take(out), e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Could not prepare the development certificate") }
        return json(o)
    }

    final class ProgressBox { let f: (Double, String) -> Void; init(_ f: @escaping (Double, String) -> Void) { self.f = f } }

    static func install(appPath: String, explicitIntent: String? = nil, progress: @escaping (Double, String) -> Void) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let box = ProgressBox(progress)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<ProgressBox>.fromOpaque(ctx).release() }
        // Breadcrumbs: if the app dies mid-install, the next launch can say where.
        UserDefaults.standard.set("Starting", forKey: "mirsa.install.stage")
        UserDefaults.standard.removeObject(forKey: "mirsa.install.lastLog")
        defer {
            UserDefaults.standard.removeObject(forKey: "mirsa.install.stage")
            UserDefaults.standard.removeObject(forKey: "mirsa.install.lastLog")
        }
        let progressCallback: @convention(c) (UnsafeMutableRawPointer?, Double, UnsafePointer<CChar>?) -> Void = { ctx, f, stage in
            guard let ctx else { return }
            let b = Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue()
            let s = stage.map { String(cString: $0) } ?? ""
            UserDefaults.standard.set(MirsaDiagnosticPrivacy.line("\(s) (\(Int(f * 100))%)"), forKey: "mirsa.install.stage")
            DispatchQueue.main.async { b.f(f, s) }
        }
        let logCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void = { _, msg in
            guard let msg else { return }
            let line = SideloadService.diagnosticStream.line(InstallErrorText.sanitize(String(cString: msg), arabic: L.isArabic))
            UserDefaults.standard.set(line, forKey: "mirsa.install.lastLog")
            DispatchQueue.main.async { AppViewModel.sharedLogSink?(line) }
        }
        let rc: Int32
        if let explicitIntent {
            guard explicitIntent == "updateInstall" || explicitIntent == "freshInstall" || explicitIntent == "setupInstall45" || explicitIntent == "selfRenew54" || explicitIntent == "selfRenew60" else {
                throw SideloadError.message("Unknown self install intent.")
            }
            rc = al_sl_install_intent43(pairingPath(), appPath, "iPhone", explicitIntent,
                progressCallback, logCallback, ctx, &out, &err)
        } else {
            rc = al_sl_install(pairingPath(), appPath, "iPhone", progressCallback, logCallback, ctx, &out, &err)
        }
        let o = take(out), e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Install failed") }
        return json(o)
    }


    /// Installs an ALREADY SIGNED .app folder (no Apple ID, no free-slot use).
    /// The profile inside the app still decides which devices accept it.
    static func installSigned(appPath: String, progress: @escaping (Double, String) -> Void) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let box = ProgressBox(progress)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<ProgressBox>.fromOpaque(ctx).release() }
        let rc = al_sl_install_signed(pairingPath(), appPath, { ctx, f, stage in
            guard let ctx else { return }
            let b = Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue()
            let s = stage.map { String(cString: $0) } ?? ""
            DispatchQueue.main.async { b.f(f, s) }
        }, { _, msg in
            guard let msg else { return }
            let line = SideloadService.diagnosticStream.line(InstallErrorText.sanitize(String(cString: msg), arabic: L.isArabic))
            DispatchQueue.main.async { AppViewModel.sharedLogSink?(line) }
        }, ctx, &out, &err)
        let o = take(out), e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Install failed") }
        return json(o)
    }

    /// Installs an App Store (FairPlay) .ipa EXACTLY as it is: no signing, no
    /// extraction, no decryption. iOS checks the purchase against the device's account.
    static func installStoreIPA(ipaPath: String, progress: @escaping (Double, String) -> Void) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let box = ProgressBox(progress)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<ProgressBox>.fromOpaque(ctx).release() }
        let rc = al_sl_install_store_ipa(pairingPath(), ipaPath, { ctx, f, stage in
            guard let ctx else { return }
            let b = Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue()
            let s = stage.map { String(cString: $0) } ?? ""
            DispatchQueue.main.async { b.f(f, s) }
        }, { _, msg in
            guard let msg else { return }
            let line = SideloadService.diagnosticStream.line(InstallErrorText.sanitize(String(cString: msg), arabic: L.isArabic))
            DispatchQueue.main.async { AppViewModel.sharedLogSink?(line) }
        }, ctx, &out, &err)
        let o = take(out), e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Install failed") }
        return json(o)
    }

    static func uninstall(bundleID: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_uninstall(pairingPath(), bundleID, nil, nil, &err)
        let e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Uninstall failed") }
    }

    static func containerSign(appDir: String) throws -> [String: Any] {
        let info = try IPAEditorService.info(in: URL(fileURLWithPath: appDir, isDirectory: true))
        if let bundleID = info["CFBundleIdentifier"] as? String, ArabicTranslatePrefs.isOn(bundleID) {
            throw SideloadError.message("التعريب ضمن الحاوية لسا مو مدعوم. افتح التطبيق من مشاريع الشهادة ووقّعه مع «ترجم للعربي». [RT28-CONTAINER-SCOPE]")
        }
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let rc = al_container_sign_as(appDir, Bundle.main.bundleIdentifier ?? "", &out, &err)
        let o = take(out), e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Signing failed") }
        return json(o)
    }

    static func containerSignFile(path: String, ident: String) throws {
        var out: UnsafeMutablePointer<CChar>? = nil
        var err: UnsafeMutablePointer<CChar>? = nil
        let rc = al_container_sign_file(path, ident, &out, &err)
        _ = take(out); let e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Signing failed") }
    }

    /// Confirms through installation_proxy that the app is installed. The app
    /// container's embedded.mobileprovision is not readable from Mirsa's sandbox
    /// on a stock iPhone, so the device reports `profile_read_from_device: false`
    /// and the expiry for the renewal verdict comes from the profile Mirsa
    /// signed and installed (`al_sl_install`'s `expires`). BLOCKS.
    static func installedProvisionStatus(bundleID: String) throws -> InstalledProvisionStatus {
        let result = try devTool("app_provision", arg: bundleID)
        guard let dict = result as? [String: Any] else {
            throw SideloadError.message("Could not confirm the installed app from the device.")
        }
        guard (dict["installed"] as? Bool) == true else {
            throw SideloadError.message("The app is not installed on this iPhone.")
        }
        var profileExpiry: Date?
        if let n = dict["expires"] as? NSNumber, n.doubleValue.isFinite, n.doubleValue > 0 {
            profileExpiry = Date(timeIntervalSince1970: n.doubleValue)
        }
        return InstalledProvisionStatus(installed: true,
                                        profileExpiry: profileExpiry,
                                        warning: dict["warning"] as? String)
    }

    /// Device tools (battery, storage, profiles, crash logs, Media files). BLOCKS.
    static func devTool(_ kind: String, arg: String = "", outPath: String = "") throws -> Any? {
        var out: UnsafeMutablePointer<CChar>? = nil
        var err: UnsafeMutablePointer<CChar>? = nil
        let rc = al_dev_tool(pairingPath(), kind, arg, outPath, &out, &err)
        let o = take(out), e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Device tool failed") }
        guard let o, let d = o.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
    }

    static func unzip(_ archive: String, to dir: String) -> Bool {
        al_zip_extract_all(archive, dir) == 0
    }
}

/// Production reader for bulk-renew verification. Kept beside SideloadService
/// (not in InstalledProvisionExpiry.swift) so the pure Foundation model and its
/// portable XCTest do not depend on the device bridge.
struct DeviceInstalledProvisionReader: InstalledProvisionReading {
    func status(bundleID: String) throws -> InstalledProvisionStatus {
        try SideloadService.installedProvisionStatus(bundleID: bundleID)
    }
}
