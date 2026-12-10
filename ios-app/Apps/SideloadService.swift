import Foundation
import Security
import AirliftFFI
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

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

    static func readLogin(noninteractive: Bool = false, using security: SecurityOperations = .live) throws -> Login? {
        loginLock.lock()
        defer { loginLock.unlock() }
        if let value = try read(loginKey, noninteractive: noninteractive, using: security) {
            guard let data = value.data(using: .utf8),
                  let login = try? JSONDecoder().decode(Login.self, from: data),
                  !login.email.isEmpty, !login.password.isEmpty else {
                // Never fall back to stale legacy credentials after a failed committed-record read.
                throw failure("decode", loginKey, errSecDecode)
            }
            return login
        }
        // Read-only compatibility for existing installations. Retain legacy items on migration.
        guard let email = try read("appleid.email", noninteractive: noninteractive, using: security),
              let password = try read("appleid.password", noninteractive: noninteractive, using: security),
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

    static func read(_ key: String, noninteractive: Bool = false, using security: SecurityOperations = .live) throws -> String? {
        var query = base(key)
        if noninteractive || al_sl_renewal_is_noninteractive() == 1 {
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        }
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

    static func get(_ key: String) -> String? {
        do { return try read(key) }
        catch {
            // A locked/inaccessible signing key is not an absent signing key.
            al_sl_renewal_require_foreground()
            return nil
        }
    }

    static func write(_ key: String, _ value: String?, using security: SecurityOperations = .live) throws {
        // Only explicit signOut() may erase credentials. Preserve old bytes on every failure.
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return }
        var query = base(key)
        if al_sl_renewal_is_noninteractive() == 1 {
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        }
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

    static func set(_ key: String, _ value: String?) {
        do { try write(key, value) }
        catch { al_sl_renewal_require_foreground() }
    }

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
    var requestID: UInt64? = nil
}

/// Bridges a blocking Rust callback to a SwiftUI sheet.
final class PromptBridge {
    static let shared = PromptBridge()
    var present: ((SideloadPrompt) -> Void)?
    var dismiss: ((UUID) -> Void)?
    private final class Request {
        let prompt: SideloadPrompt
        let wake = DispatchSemaphore(value: 0)
        var answer: String?
        init(_ prompt: SideloadPrompt) { self.prompt = prompt }
    }
    private let lock = NSLock()
    private var pending: [UInt64: Request] = [:]

    /// Each callback owns its waiter. Cancellation and stale UI cannot signal another request.
    func ask(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let idText = obj["request_id"] as? String, let id = UInt64(idText) else { return nil }
        if (obj["kind"] as? String) == "cancel_prompt" {
            cancel(id)
            return nil
        }
        guard let type = obj["kind"] as? String, ["max_certs", "two_factor"].contains(type) else { return nil }
        let kind: SideloadPrompt.Kind = type == "max_certs" ? .maxCerts : .twoFactor
        let phones = ((obj["numbers"] as? [[String: Any]]) ?? []).compactMap { n -> SideloadPrompt.Phone? in
            guard let id = n["id"] as? Int else { return nil }
            return .init(id: id, number: n["numberWithDialCode"] as? String ?? "")
        }
        let certs = ((obj["certs"] as? [[String: Any]]) ?? []).map {
            SideloadPrompt.Cert(name: $0["name"] as? String ?? "", machine: $0["machine_name"] as? String ?? "", serial: $0["serial"] as? String ?? "")
        }
        let prompt = SideloadPrompt(kind: kind, sms: obj["sms"] as? Bool ?? false,
                                    lastError: obj["lastError"] as? String,
                                    phones: phones, certs: certs, requestID: id)
        let request = Request(prompt)
        lock.lock()
        guard al_sl_prompt_is_active(id) == 1, pending[id] == nil else { lock.unlock(); return nil }
        pending[id] = request
        lock.unlock()
        DispatchQueue.main.async {
            self.lock.lock()
            let active = self.pending[id] === request
            self.lock.unlock()
            if active { self.present?(prompt) }
        }
        request.wake.wait()
        lock.lock(); let answer = request.answer; lock.unlock()
        return answer
    }

    @discardableResult
    func respond(_ value: String?, to promptID: UUID) -> Bool {
        lock.lock()
        guard let pair = pending.first(where: { $0.value.prompt.id == promptID }) else { lock.unlock(); return false }
        let request = pending.removeValue(forKey: pair.key)!
        request.answer = value
        lock.unlock()
        request.wake.signal()
        return true
    }

    private func cancel(_ id: UInt64) {
        lock.lock(); let request = pending.removeValue(forKey: id); lock.unlock()
        guard let request else { return }
        request.wake.signal()
        DispatchQueue.main.async { self.dismiss?(request.prompt.id) }
    }

    func cancelAll() {
        lock.lock(); let requests = Array(pending.values); pending.removeAll(); lock.unlock()
        for request in requests {
            request.wake.signal()
            DispatchQueue.main.async { self.dismiss?(request.prompt.id) }
        }
    }
}

// MARK: - FFI wrapper

// Opaque handles keep native cancellation alive until the blocking call returns.
final class RenewalOperation: @unchecked Sendable {
    let id: UInt64
    var journalPath: String?
    let noninteractive: Bool
    init(noninteractive: Bool = true) {
        self.noninteractive = noninteractive
        id = al_sl_renewal_create_with_policy(noninteractive ? 1 : 0)
    }
    private let lock = NSLock()
    private var stopped = false
    deinit { al_sl_renewal_free(id) }
    func cancel() { lock.lock(); stopped = true; lock.unlock(); al_sl_renewal_cancel(id) }
    func check() throws {
        lock.lock(); let value = stopped; lock.unlock()
        if value || Task<Never, Never>.isCancelled { throw CancellationError() }
    }
    func perform<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withTaskCancellationHandler(operation: {
            try check()
            // Await the actual native exit, never merely enqueue and report success.
            return try await Task.detached { try self.check(); return try body() }.value
        }, onCancel: { self.cancel() })
    }
    static let cancelledMessage = "تم إلغاء التجديد."
    static let foregroundMessage = "افتح مرسى لإكمال تسجيل الدخول أو التحقق أو الشهادة أو الاقتران."
    static let unknownMessage = "نتيجة التثبيت غير مؤكدة. افتح مرسى وتحقق من التطبيق قبل إعادة المحاولة."
    static func nativeError(_ message: String) -> Error {
        if message.contains("[RENEW-UNCONFIRMED]") { return SideloadError.renewalUnconfirmed }
        if message.contains("[RENEW-FOREGROUND]") { return SideloadError.renewalForegroundRequired }
        if message.contains("[RENEW-CANCELLED]") { return CancellationError() }
        return SideloadError.message(message)
    }
}

enum SideloadError: LocalizedError {
    case message(String)
    case renewalUnconfirmed
    case renewalForegroundRequired
    var errorDescription: String? {
        if case .message(let m) = self {
            if let failure = DeviceConnectionFailure(m) {
                return L.t("err.device") + "\n\n" + failure.message(arabic: L.isArabic)
            }
            return InstallErrorText.sanitize(m, arabic: L.isArabic)
        }
        if case .renewalUnconfirmed = self { return RenewalOperation.unknownMessage }
        if case .renewalForegroundRequired = self { return RenewalOperation.foregroundMessage }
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

    static func renewalSessionActive(_ operation: RenewalOperation) throws -> Bool {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_renewal_session(operation.id, &out, &err)
        let value = take(out), reason = take(err)
        if rc != 0 { throw RenewalOperation.nativeError(reason ?? RenewalOperation.foregroundMessage) }
        return json(value)["active"] as? Bool == true
    }

    static func renewalReconcile(_ operation: RenewalOperation, path: String) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_renewal_reconcile(operation.id, pairingPath(), path, &out, &err)
        let value = take(out), reason = take(err)
        if rc != 0 { throw RenewalOperation.nativeError(reason ?? RenewalOperation.unknownMessage) }
        return json(value)
    }

    static func login(email: String, password: String, renewal: RenewalOperation? = nil) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let anisette = UserDefaults.standard.string(forKey: "apps.anisetteURL") ?? ""
        let prompt: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? = { _, json in
            guard al_sl_renewal_is_noninteractive() == 0, let json else { return nil }
            guard let a = PromptBridge.shared.ask(String(cString: json)) else { return nil }
            return strdup(a)
        }
        // Keep the persistent session foreground-capable. Native operation scope
        // suppresses this callback only for the current no-UI operation.
        let rc: Int32
        if let renewal {
            try renewal.check()
            rc = al_sl_renewal_login(renewal.id, email, password, anisette, prompt, nil, &out, &err)
        } else {
            rc = al_sl_login(email, password, anisette, prompt, nil, &out, &err)
        }
        let o = take(out), e = take(err)
        if rc != 0 { throw RenewalOperation.nativeError(e ?? "Sign-in failed") }
        return json(o)
    }

    /// PairingController is @MainActor; resolve the pairing path on the main thread
    /// so these blocking FFI calls can run from any context.
    private static func pairingPath() -> String {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { PairingController.pairingFilePath() }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { PairingController.pairingFilePath() }
        }
    }

    static func logout() { al_sl_logout() }

    static func accountInfo() throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?
        var err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_account_info(&out, &err)
        let o = take(out), e = take(err)
        if rc != 0 { throw SideloadError.message(e ?? "Account info failed") }
        return json(o)
    }

    final class ProgressBox { let f: (Double, String) -> Void; init(_ f: @escaping (Double, String) -> Void) { self.f = f } }

    static func install(appPath: String, explicitIntent: String? = nil, mergeEntitlements: Bool = false, renewal: RenewalOperation? = nil, progress: @escaping (Double, String) -> Void) throws -> [String: Any] {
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
        if let renewal {
            try renewal.check()
            guard explicitIntent == nil else { throw SideloadError.message("Unsupported renewal intent") }
            guard let path = renewal.journalPath else { throw SideloadError.renewalForegroundRequired }
            let journalRC = al_sl_renewal_set_journal(renewal.id, path, &out, &err)
            let _ = take(out), journalError = take(err)
            out = nil; err = nil
            if journalRC != 0 { throw RenewalOperation.nativeError(journalError ?? RenewalOperation.unknownMessage) }
            if mergeEntitlements {
                rc = al_sl_install_merge46(renewal.id, pairingPath(), appPath, "iPhone", "install", progressCallback, logCallback, ctx, &out, &err)
            } else {
                rc = al_sl_renewal_install(renewal.id, pairingPath(), appPath, "iPhone", progressCallback, logCallback, ctx, &out, &err)
            }
        } else if let explicitIntent {
            guard explicitIntent == "updateInstall" || explicitIntent == "freshInstall" || explicitIntent == "setupInstall45" else {
                throw SideloadError.message("Unknown self install intent.")
            }
            if mergeEntitlements {
                rc = al_sl_install_merge46(0, pairingPath(), appPath, "iPhone", explicitIntent, progressCallback, logCallback, ctx, &out, &err)
            } else {
                rc = al_sl_install_intent43(pairingPath(), appPath, "iPhone", explicitIntent,
                    progressCallback, logCallback, ctx, &out, &err)
            }
        } else {
            if mergeEntitlements {
                rc = al_sl_install_merge46(0, pairingPath(), appPath, "iPhone", "install", progressCallback, logCallback, ctx, &out, &err)
            } else {
                rc = al_sl_install(pairingPath(), appPath, "iPhone", progressCallback, logCallback, ctx, &out, &err)
            }
        }
        let o = take(out), e = take(err)
        if rc != 0 { throw RenewalOperation.nativeError(e ?? "Install failed") }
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

/// Scoped prerequisite migration. Never changes unrelated files, credentials or device data.
enum RenewalFiles {
    static func prepare(_ url: URL, directory: Bool, background: Bool) throws {
        let fm = FileManager.default
        if directory { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        // Reading attributes itself may fail before first unlock. Never call that "absent".
        let attributes = try fm.attributesOfItem(atPath: url.path)
        #if os(iOS)
        if background {
            guard attributes[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication else {
                throw SideloadError.renewalForegroundRequired
            }
        } else {
            try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                 ofItemAtPath: url.path)
        }
        #endif
        if !directory {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            _ = try file.read(upToCount: 1)
        }
    }
    static func writable(_ directory: URL) throws {
        let probe = directory.appendingPathComponent(".renewal-preflight-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: probe) }
        #if os(iOS)
        try Data([0]).write(to: probe, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try Data([0]).write(to: probe, options: .withoutOverwriting)
        #endif
        let file = try FileHandle(forWritingTo: probe)
        defer { try? file.close() }
        try file.synchronize()
    }
    static func read(_ path: URL) throws -> [String: Any]? {
        do {
            let data = try Data(contentsOf: path)
            guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw SideloadError.renewalUnconfirmed
            }
            return result
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
    static func syncDirectory(_ path: URL) throws {
        let descriptor = open(path.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = close(descriptor) }
        guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    static func acknowledge(_ path: URL) throws {
        try FileManager.default.removeItem(at: path)
        try syncDirectory(path.deletingLastPathComponent())
    }
}

enum AppRenewalResult: Equatable {
    case renewed, cancelled, busy, foregroundRequired, unconfirmed, failed(String)
    var succeeded: Bool { self == .renewed }
    var message: String {
        switch self {
        case .renewed: return L.f("toast.refreshed", 1)
        case .cancelled: return RenewalOperation.cancelledMessage
        case .busy: return "مرسى مشغول، جرّب بعد شوي."
        case .foregroundRequired: return RenewalOperation.foregroundMessage
        case .unconfirmed: return RenewalOperation.unknownMessage
        case .failed(let message): return message
        }
    }
}
