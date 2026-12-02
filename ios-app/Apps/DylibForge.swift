import SwiftUI
import CryptoKit
import Security
import UIKit

// MARK: - Dylib Forge (Tools › مصنع الأدوات)
//
// Builds a dylib from user-pasted code on the staging build server
// (HANDOFF dylib-forge30). The server compiles; the app never runs, loads or
// injects the result automatically — the downloaded dylib is offered to the
// existing signing/inject flow (ForgeChatInjectSheet) like any other tweak
// artifact. No claim is made about the safety of compiled user code.
//
// Token: automatic registration (30 November follow-up). On first use the
// app registers this already-verified device with the staging build server
// (POST /dylib_register, HANDOFF "Automatic device registration") using
// Mirsa's existing ForgeFix identity — Supabase session + device UUID +
// device token — read-only, never created or replaced here. The returned
// device_token is stored silently in the Keychain (ThisDeviceOnly) and
// reused as the bearer for submit/status/download. No token field, no
// pasting, no operator provisioning in the UI. A 401 on the forge token
// re-registers once and retries once; registration itself is staging-only,
// for the owner's verified device.

// MARK: - Text (en, ar, de, ckb, kmr)
//
// Follows ForgeChatInjectText: tr5 statics (German included). Sorani/Kurmanji
// use the codebase's existing short words where they exist; long explanations
// fall back to Arabic — the same fallback MirsaTr.pick uses for missing Kurdish.

enum DylibForgeText {
    static var tab: String { tr5("Dylib Forge", "مصنع الأدوات", de: "Dylib-Forge", ckb: "Dylib Forge", kmr: "Dylib Forge") }
    static var subtitle: String { tr5("Build a dylib from pasted code", "ابنِ dylib من كود بتلصقو", de: "Baue ein Dylib aus eingefügtem Code", ckb: "ابنِ dylib من كود بتلصقو", kmr: "ابنِ dylib من كود بتلصقو") }

    static var name: String { tr5("Name", "الاسم", de: "Name", ckb: "ناو", kmr: "Nav") }
    static var namePlaceholder: String { tr5("MyLibrary", "MyLibrary", de: "MyLibrary", ckb: "MyLibrary", kmr: "MyLibrary") }
    static var nameHint: String { tr5("Starts with an ASCII letter, then letters, digits, _ or -, max 64 chars.", "بيبلش بحرف إنجليزي، وبعدين أحرف وأرقام و_ و-، حد 64 حرف.", de: "Beginnt mit einem ASCII-Buchstaben, dann Buchstaben, Ziffern, _ oder -, max. 64 Zeichen.", ckb: "بيبلش بحرف إنجليزي، وبعدين أحرف وأرقام و_ و-، حد 64 حرف.", kmr: "بيبلش بحرف إنجليزي، وبعدين أحرف وأرقام و_ و-، حد 64 حرف.") }
    static var nameInvalid: String { tr5("The name must start with an ASCII letter and contain only letters, digits, _ or -, max 64 chars.", "الاسم لازم يبلش بحرف إنجليزي ويكون أحرف/أرقام/_/- بس، حد 64 حرف.", de: "Der Name muss mit einem ASCII-Buchstaben beginnen und darf nur Buchstaben, Ziffern, _ oder - enthalten, max. 64 Zeichen.", ckb: "الاسم لازم يبلش بحرف إنجليزي ويكون أحرف/أرقام/_/- بس، حد 64 حرف.", kmr: "الاسم لازم يبلش بحرف إنجليزي ويكون أحرف/أرقام/_/- بس، حد 64 حرف.") }
    static var nameEmpty: String { tr5("Enter a name for the tool.", "اكتب اسم للأداة.", de: "Gib einen Namen für das Tool ein.", ckb: "اكتب اسم للأداة.", kmr: "اكتب اسم للأداة.") }

    static var language: String { tr5("Language", "اللغة", de: "Sprache", ckb: "زمان", kmr: "Ziman") }

    static var code: String { tr5("Code", "الكود", de: "Code", ckb: "کۆد", kmr: "Kod") }
    // Patch #71 — paste / clear above the code field, and the post-build
    // "clear the code?" question.
    static var paste: String { tr5("Paste", "لصق", de: "Einfügen", ckb: "لەبەرگرتنەوە", kmr: "Bipêve") }
    static var clear: String { tr5("Clear", "مسح", de: "Leeren", ckb: "سڕینەوە", kmr: "Paqij bike") }
    static var clearDraftTitle: String { tr5("Clear the name and code?", "تمسح الاسم والكود؟", de: "Name und Code löschen?", ckb: "ناو و کۆدەکە بسڕیتەوە؟", kmr: "Nav û kodê paqij bikî?") }
    static var clearDraftNote: String { tr5("The saved draft is cleared too.", "المسودة المحفوظة بتنمسح كمان.", de: "Auch der gespeicherte Entwurf wird gelöscht.", ckb: "ڕەشنووسی پاشەکەوتکراویش دەسڕدرێتەوە.", kmr: "Reşnivîsa tomarkirî jî tê jêbirin.") }
    static var clearCodeTitle: String { tr5("Clear the code?", "تمسح الكود؟", de: "Code löschen?", ckb: "کۆدەکە بسڕیتەوە؟", kmr: "Kodê paqij bikî?") }
    static var clearCodeNote: String { tr5("The tool is built. Clear the code for the next one? The name stays.", "الأداة انبنت. تمسح الكود مشان اللي بعدو؟ الاسم بيضل.", de: "Das Tool ist gebaut. Code für das nächste löschen? Der Name bleibt.", ckb: "ئامرازەکە دروستکرا. کۆدەکە بسڕیتەوە بۆ ئەوەی دواتر؟ ناوەکە دەمێنێتەوە.", kmr: "Amûr hat çêkirin. Kodê ji bo ya din paqij bikî? Nav dimîne.") }
    static var keep: String { tr5("Keep it", "خلّيه", de: "Behalten", ckb: "بیهێڵەرەوە", kmr: "Bihêle") }
    static var codePlaceholder: String { tr5("Paste the code here…", "الصق الكود هون…", de: "Code hier einfügen…", ckb: "الصق الكود هون…", kmr: "الصق الكود هون…") }
    static var codeEmpty: String { tr5("Paste the code first.", "الصق الكود أولاً.", de: "Füge zuerst den Code ein.", ckb: "الصق الكود أولاً.", kmr: "الصق الكود أولاً.") }
    static func codeTooBig(_ max: Int) -> String { tr5("The code is larger than \(max) bytes.", "الكود أكبر من \(max) بايت.", de: "Der Code ist größer als \(max) Byte.", ckb: "الكود أكبر من \(max) بايت.", kmr: "الكود أكبر من \(max) بايت.") }

    static var build: String { tr5("Build", "اصنع", de: "Bauen", ckb: "دروستکردن", kmr: "Avakirin") }
    static var building: String { tr5("Building…", "عم يبني…", de: "Wird gebaut…", ckb: "عم يبني…", kmr: "عم يبني…") }

    static var queued: String { tr5("Queued", "بالانتظار", de: "In Warteschlange", ckb: "لە ڕیز", kmr: "Di rêzê de") }
    static var buildingStatus: String { tr5("Building", "عم يتبنى", de: "Wird gebaut", ckb: "عم يتبنى", kmr: "عم يتبنى") }
    static var ready: String { tr5("Ready", "جاهز", de: "Fertig", ckb: "ئامادەیە", kmr: "Amade ye") }
    static var failed: String { tr5("Failed", "فشل", de: "Fehlgeschlagen", ckb: "شکستی هێنا", kmr: "Têk çû") }

    static var download: String { tr5("Download dylib", "تنزيل dylib", de: "Dylib laden", ckb: "داگرتنی dylib", kmr: "Dylib daxîne") }
    static var useInSigning: String { tr5("Use in signing", "استخدمو بالتوقيع", de: "Beim Signieren verwenden", ckb: "استخدمو بالتوقيع", kmr: "استخدمو بالتوقيع") }
    static var share: String { ForgeChatText.share }
    static var downloadedVerified: String { tr5("File downloaded and verified.", "انحمّل الملف واتحقق منو.", de: "Datei geladen und geprüft.", ckb: "انحمّل الملف واتحقق منو.", kmr: "انحمّل الملف واتحقق منو.") }
    static var copyLog: String { tr5("Copy log", "نسخ السجل", de: "Protokoll kopieren", ckb: "نسخ السجل", kmr: "نسخ السجل") }
    static var copied: String { tr5("Copied", "اننسخ", de: "Kopiert", ckb: "اننسخ", kmr: "اننسخ") }
    static var buildLog: String { tr5("Build log", "سجل البناء", de: "Build-Protokoll", ckb: "Build log", kmr: "Build log") }

    static var size: String { tr5("Size", "الحجم", de: "Größe", ckb: "قەبارە", kmr: "Mezinahî") }
    static var architectures: String { tr5("Architectures", "المعماريات", de: "Architekturen", ckb: "Architectures", kmr: "Architectures") }
    static var job: String { tr5("Job", "الشغلة", de: "Job", ckb: "Job", kmr: "Job") }

    static var stopFollowing: String { tr5("Stop following", "إيقاف المتابعة", de: "Verfolgung stoppen", ckb: "إيقاف المتابعة", kmr: "إيقاف المتابعة") }
    static var resumeFollowing: String { tr5("Follow again", "تابع من جديد", de: "Erneut verfolgen", ckb: "تابع من جديد", kmr: "تابع من جديد") }
    static var stopFollowingNote: String { tr5("This only stops following — the build continues on the server and you can check its result when you come back.", "هاد بيوقف المتابعة بس — البناء بيكمل عالسيرفر وبتقدر ترجع تشوف نتيجتو.", de: "Das stoppt nur die Verfolgung — der Build läuft auf dem Server weiter und du kannst später nachsehen.", ckb: "هاد بيوقف المتابعة بس — البناء بيكمل عالسيرفر وبتقدر ترجع تشوف نتيجتو.", kmr: "هاد بيوقف المتابعة بس — البناء بيكمل عالسيرفر وبتقدر ترجع تشوف نتيجتو.") }

    static var draftKept: String { tr5("Your draft is kept — the code and name were not cleared.", "مسودتك محفوظة — الكود والاسم ما انمسحوا.", de: "Dein Entwurf bleibt erhalten — Code und Name wurden nicht gelöscht.", ckb: "مسودتك محفوظة — الكود والاسم ما انمسحوا.", kmr: "مسودتك محفوظة — الكود والاسم ما انمسحوا.") }
    static var safetyNote: String { tr5("Compiled code runs like any tweak — review the code before you use it.", "الكود المترجم بيشتغل متل أي تويك — راجع الكود قبل ما تستعملو.", de: "Kompilierter Code läuft wie jeder Tweak — prüfe den Code, bevor du ihn verwendest.", ckb: "الكود المترجم بيشتغل متل أي تويك — راجع الكود قبل ما تستعملو.", kmr: "الكود المترجم بيشتغل متل أي تويك — راجع الكود قبل ما تستعملو.") }

    static var registrationUnavailable: String { tr5("Could not register this device with Dylib Forge — check that you are signed in and try again.", "تعذّر تسجيل الجهاز بمصنع الأدوات — تأكد من تسجيل الدخول وجرّب مرة تانية.", de: "Dieses Gerät konnte nicht für Dylib Forge registriert werden — prüfe, ob du angemeldet bist, und versuche es erneut.", ckb: "تعذّر تسجيل الجهاز بمصنع الأدوات — تأكد من تسجيل الدخول وجرّب مرة تانية.", kmr: "تعذّر تسجيل الجهاز بمصنع الأدوات — تأكد من تسجيل الدخول وجرّب مرة تانية.") }
    static var registrationRateLimited: String { tr5("Too many registration attempts — try again later.", "محاولات تسجيل كتيرة — جرّب بعد شوي.", de: "Zu viele Registrierungsversuche — später erneut versuchen.", ckb: "محاولات تسجيل كتيرة — جرّب بعد شوي.", kmr: "محاولات تسجيل كتيرة — جرّب بعد شوي.") }
    static var requestSize: String { tr5("The build request was rejected (invalid size).", "انرفض طلب البناء (حجم غير صالح).", de: "Die Build-Anfrage wurde abgelehnt (ungültige Größe).", ckb: "انرفض طلب البناء (حجم غير صالح).", kmr: "انرفض طلب البناء (حجم غير صالح).") }

    static var dailyLimit: String { tr5("Daily limit reached (10 per day) — try again tomorrow.", "وصلت للحد اليومي (10 باليوم) — جرّب بكرا.", de: "Tageslimit erreicht (10 pro Tag) — morgen erneut versuchen.", ckb: "وصلت للحد اليومي (10 باليوم) — جرّب بكرا.", kmr: "وصلت للحد اليومي (10 باليوم) — جرّب بكرا.") }
    static var networkError: String { tr5("Could not reach the build server — check your connection and try again.", "تعذّر الاتصال بسيرفر البناء — تأكد من الاتصال وجرّب.", de: "Build-Server nicht erreichbar — Verbindung prüfen und erneut versuchen.", ckb: "تعذّر الاتصال بسيرفر البناء — تأكد من الاتصال وجرّب.", kmr: "تعذّر الاتصال بسيرفر البناء — تأكد من الاتصال وجرّب.") }
    static var jobNotFound: String { tr5("This job was not found — it may have expired or belong to another device.", "الشغلة مو موجودة — يمكن انحذفت أو لجهاز تاني.", de: "Dieser Job wurde nicht gefunden — er ist vielleicht abgelaufen oder gehört zu einem anderen Gerät.", ckb: "الشغلة مو موجودة — يمكن انحذفت أو لجهاز تاني.", kmr: "الشغلة مو موجودة — يمكن انحذفت أو لجهاز تاني.") }
    static var verifying: String { tr5("Verifying the file…", "عم يتحقق من الملف…", de: "Datei wird geprüft…", ckb: "عم يتحقق من الملف…", kmr: "عم يتحقق من الملف…") }
}

// MARK: - Device token (Keychain)
//
// Mirrors ToolsStoreAdminToken exactly: its own Keychain service, load/save/
// delete. The token is written only by automatic registration
// (DylibForgeRegistration), never pasted by the user; the same service is
// kept so a token registered by an earlier build keeps working.

enum DylibForgeToken {
    private static let service = "mirsa.dylibForge.deviceToken"
    private static let account = "device"

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func load() -> String? {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        guard status == errSecSuccess, let data = value as? Data,
              let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { return nil }
        return token
    }

    /// Saves (or rotates) the token. Returns false when the Keychain refuses the write.
    static func save(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let data = Data(trimmed.utf8)
        let q = query()
        if SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess { return true }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        SecItemDelete(query() as CFDictionary)
    }
}

// MARK: - Automatic registration (30 November follow-up)
//
// POST /dylib_register on the staging build server (HANDOFF "Automatic
// device registration"): the app registers this already-verified device
// using Mirsa's existing ForgeFix identity — Supabase session + device UUID
// + device token — read-only, never created or replaced here. The returned
// device_token is stored silently in the same Keychain item (ThisDeviceOnly)
// and reused as the bearer for submit/status/download. Registration is
// transactional and idempotent server-side: a lost response returns the same
// token and keeps the shared 10/day quota. Single-flight: one shared
// in-flight registration even if the screen opens twice in parallel.

actor DylibForgeRegistration {
    static let shared = DylibForgeRegistration()
    private var inflight: Task<String, Error>?

    /// Returns a stored forge token, or registers once to get one. Concurrent
    /// callers share the single in-flight registration.
    func ensureToken() async throws -> String {
        if let saved = DylibForgeToken.load() { return saved }
        if let running = inflight { return try await running.value }
        let task = Task<String, Error> { try await Self.registerOnce() }
        inflight = task
        do {
            let token = try await task.value
            inflight = nil
            return token
        } catch {
            inflight = nil
            throw error
        }
    }

    /// One registration attempt: read-only ForgeFix identity, POST
    /// /dylib_register, store the returned token. A 401 refreshes the
    /// Supabase session once and retries once; a 429 is a clear error with
    /// no further retry.
    private static func registerOnce() async throws -> String {
        do {
            let maybeCreds = await MainActor.run { MirsaRequestReadyNotifications.existingCredentials() }
            guard let creds = maybeCreds else {
                throw DylibForgeClient.Failure.registrationUnavailable
            }
            return try await registerAndStore(credentials: creds)
        } catch let f as DylibForgeClient.Failure {
            guard case .unauthorized = f else { throw f }
            // The session may have expired between the read and the call:
            // refresh once, re-read the (unchanged) device identity, retry once.
            let jwt = try await refreshedSessionToken()
            guard let user = try? ForgeClient.fixUserID(jwt),
                  let creds = try? ForgeClient.existingFixCredentials(bearer: jwt, user: user) else {
                throw DylibForgeClient.Failure.registrationUnavailable
            }
            return try await registerAndStore(credentials: creds)
        }
    }

    private static func registerAndStore(credentials: ForgeFixCredentials) async throws -> String {
        let token = try await DylibForgeClient.register(credentials: credentials)
        guard DylibForgeToken.save(token) else {
            throw DylibForgeClient.Failure.registrationUnavailable
        }
        return token
    }

    private static func refreshedSessionToken() async throws -> String {
        let auth = DiscoveryAuthClient(projectURL: URL(string: WebBackendConfig.defaultProject)!,
            publishableKey: WebBackendConfig.defaultPublishableKey,
            store: KeychainSessionStore(), http: SafeMetadataHTTP())
        return try await auth.token(forceRefresh: true)
    }
}

// MARK: - Client
//
// Staging API (HANDOFF dylib-forge30): POST / with {"action": ...} and
// `Authorization: Bearer <device token>`. Submit returns 202 + job_id;
// status returns queued/building/ready/failed; downloads are GETs with the
// same bearer. The job id alone grants nothing — every call needs the token.

enum DylibForgeClient {
    /// Staging build server. A plain endpoint address, not a secret; the
    /// per-device bearer is the only credential.
    static let base = URL(string: "https://brusquely-shamefully-weighty-woodcock.kitten.space")!
    static let maxCodeBytes = 512_000
    /// The API default; the UI does not expose a target picker (contract 13.0–29.9).
    static let defaultDeploymentTarget = "15.0"

    enum Language: String, CaseIterable, Identifiable {
        case logos, objc, swift, c
        var id: String { rawValue }
        /// Short label for the segmented picker.
        var label: String {
            switch self {
            case .logos: return "Logos"
            case .objc: return "Obj-C"
            case .swift: return "Swift"
            case .c: return "C"
            }
        }
    }

    enum Failure: Error, LocalizedError {
        case unauthorized
        case dailyLimit
        case badRequest(String)
        case registrationUnavailable
        case registrationRateLimited
        case jobNotFound
        case server(Int, String?)
        case network(Error)
        case invalidResponse
        case downloadMismatch

        var errorDescription: String? {
            switch self {
            case .unauthorized: return DylibForgeText.registrationUnavailable
            case .dailyLimit: return DylibForgeText.dailyLimit
            case .badRequest(let m): return m
            case .registrationUnavailable: return DylibForgeText.registrationUnavailable
            case .registrationRateLimited: return DylibForgeText.registrationRateLimited
            case .jobNotFound: return DylibForgeText.jobNotFound
            case .server(_, let m): return m ?? DylibForgeText.networkError
            case .network: return DylibForgeText.networkError
            case .invalidResponse: return DylibForgeText.networkError
            case .downloadMismatch: return ForgeChatText.dlFailed
            }
        }
    }

    struct SubmitResponse: Decodable {
        let jobID: String
        enum CodingKeys: String, CodingKey { case jobID = "job_id" }
    }

    struct StatusResponse: Decodable {
        let jobID: String
        let status: String
        let error: String?
        let buildLog: String?
        let logURL: URL?
        let downloadURL: URL?
        let sha256: String?
        let size: Int64?
        let architectures: [String]?
        /// Real GitHub-run stage from the server (#34): "queued" / "decrypt" /
        /// "assemble" / "encrypt_upload". Absent on older servers.
        let stage: String?
        enum CodingKeys: String, CodingKey {
            case jobID = "job_id", status, error
            case buildLog = "build_log", logURL = "log_url", downloadURL = "download_url"
            case sha256, size, architectures, stage
        }
    }

    /// Name rule from the contract: ASCII letter first, then letters, digits,
    /// underscore or hyphen, at most 64 chars.
    static func isValidName(_ name: String) -> Bool {
        guard (1...64).contains(name.count), let first = name.first,
              first.isASCII, first.isLetter else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    static func codeByteCount(_ code: String) -> Int { code.data(using: .utf8)?.count ?? 0 }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func post(_ body: [String: Any], token: String, timeout: TimeInterval = 60) async throws -> (Data, Int) {
        let payload = try JSONSerialization.data(withJSONObject: body)
        var req = URLRequest(url: base, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        // The body was computed but never attached before this fix, so every
        // call went out empty (Content-Length 0) and the server answered 413
        // "request_size" — which the client then misreported as the code
        // being larger than 512000 bytes, for any code at all.
        req.httpBody = payload
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: req)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            throw Failure.network(error)
        }
    }

    private static func errorMessage(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
    }

    /// Translates a server error code to user-facing text. Known codes get a
    /// proper message; anything else is shown verbatim — the server's real
    /// error is never replaced by a client guess.
    static func serverMessage(_ data: Data) -> String? {
        guard let code = errorMessage(data) else { return nil }
        switch code {
        case "code_size_max_512000_bytes": return DylibForgeText.codeTooBig(maxCodeBytes)
        case "name": return DylibForgeText.nameInvalid
        case "request_size": return DylibForgeText.requestSize
        case "daily_limit_10": return DylibForgeText.dailyLimit
        case "device_auth_required", "existing_device_auth_required": return DylibForgeText.registrationUnavailable
        default: return code
        }
    }

    /// For Logos / Obj-C only: prepends the UIKit + Foundation imports when
    /// the code lacks them, so the build never fails on a missing import.
    /// Each import is added only when no such import line exists already.
    static func ensureImports(code: String, language: Language) -> String {
        guard language == .logos || language == .objc else { return code }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return code }
        var missing: [String] = []
        if !hasImport(code: code, header: "UIKit/UIKit\\.h", module: "UIKit") {
            missing.append("#import <UIKit/UIKit.h>")
        }
        if !hasImport(code: code, header: "Foundation/Foundation\\.h", module: "Foundation") {
            missing.append("#import <Foundation/Foundation.h>")
        }
        guard !missing.isEmpty else { return code }
        return (missing + [code]).joined(separator: "\n")
    }

    /// True when the code has a real import line for the header or the module.
    /// Only import lines count — a mention inside a comment doesn't.
    private static func hasImport(code: String, header: String, module: String) -> Bool {
        let pattern = "^[ \\t]*#\\s*(?:import|include)\\s*[<\"]" + header + "[>\"]"
            + "|^[ \\t]*@import\\s+" + module + "\\s*;"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return false }
        return regex.firstMatch(in: code, options: [], range: NSRange(code.startIndex..., in: code)) != nil
    }

    /// 202 + job_id. Dispatch failures still return a durable job id; polling
    /// then reports the specific error.
    static func submit(code: String, name: String, language: Language, token: String) async throws -> String {
        // Defensive: the model normalizes the visible code too, but any other
        // submit path still gets the imports.
        let code = ensureImports(code: code, language: language)
        let (data, status) = try await post([
            "action": "dylib_submit",
            "code": code,
            "name": name,
            "language": language.rawValue,
            "deployment_target": defaultDeploymentTarget,
        ], token: token)
        switch status {
        case 202:
            guard let r = try? JSONDecoder().decode(SubmitResponse.self, from: data) else { throw Failure.invalidResponse }
            return r.jobID
        case 401: throw Failure.unauthorized
        case 429: throw Failure.dailyLimit
        case 400: throw Failure.badRequest(serverMessage(data) ?? DylibForgeText.nameInvalid)
        default: throw Failure.server(status, serverMessage(data))
        }
    }

    static func status(jobID: String, token: String) async throws -> StatusResponse {
        let (data, status) = try await post(["action": "dylib_status", "job_id": jobID], token: token)
        switch status {
        case 200:
            guard let r = try? JSONDecoder().decode(StatusResponse.self, from: data) else { throw Failure.invalidResponse }
            return r
        case 401: throw Failure.unauthorized
        case 404: throw Failure.jobNotFound
        case 429: throw Failure.dailyLimit
        default: throw Failure.server(status, serverMessage(data))
        }
    }

    struct RegisterResponse: Decodable {
        let deviceToken: String
        enum CodingKeys: String, CodingKey { case deviceToken = "device_token" }
    }

    /// POST /dylib_register with Mirsa's existing ForgeFix identity
    /// (Supabase session + device UUID + device token). Returns the forge
    /// device_token. The server is idempotent: concurrent or repeated calls
    /// return the same token and keep the shared 10/day quota. Staging-only,
    /// for the owner's already-verified device — nothing is enrolled here.
    static func register(credentials: ForgeFixCredentials) async throws -> String {
        var req = URLRequest(url: base.appendingPathComponent("dylib_register"),
                             cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer " + credentials.accessToken, forHTTPHeaderField: "Authorization")
        req.setValue(credentials.deviceID, forHTTPHeaderField: "x-mirsa-device")
        req.setValue(credentials.deviceToken, forHTTPHeaderField: "x-mirsa-device-token")
        req.httpBody = Data("{}".utf8)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let status: Int
        do {
            let (d, response) = try await session.data(for: req)
            data = d
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch {
            throw Failure.network(error)
        }
        switch status {
        case 200:
            guard let r = try? JSONDecoder().decode(RegisterResponse.self, from: data),
                  !r.deviceToken.isEmpty else { throw Failure.invalidResponse }
            return r.deviceToken
        case 401: throw Failure.unauthorized
        case 429: throw Failure.registrationRateLimited
        default: throw Failure.server(status, serverMessage(data))
        }
    }

    /// Download task with the same bearer (the HANDOFF requires it: the job id
    /// / URL alone grants no access). Returns the system temp file; the caller
    /// verifies sha256 + size and moves it promptly.
    static func download(url: URL, token: String) async throws -> URL {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (tmp, response) = try await session.download(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw Failure.unauthorized }
        guard code == 200 else { throw Failure.server(code, nil) }
        // The bearer must never follow a redirect off the build server.
        guard response.url?.host == base.host else { throw Failure.invalidResponse }
        return tmp
    }
}

// MARK: - Model

/// Owns the draft, the token, the build phase and the poll loop. The draft
/// (name/language/code) is never cleared — not on failure, not on success —
/// and is saved to UserDefaults so it survives leaving the section. The
/// in-flight job id is saved too, so a build that is still running when the
/// section is left resumes polling when it is opened again; the job id alone
/// grants nothing, the bearer stays in the Keychain. There is no server-side
/// cancel API: "stop following" only stops the local poll loop.

@MainActor
final class DylibForgeModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case submitting
        case polling(jobID: String, status: String)
        case stopped(jobID: String)
        case ready(ReadyInfo)
        case failed(message: String, log: String?, step: ForgeBuildStep, errorLine: String?)
        case error(String)
    }

    struct ReadyInfo: Equatable {
        let jobID: String
        let name: String
        let downloadURL: URL
        let sha256: String
        let size: Int64
        let architectures: [String]
        let log: String?
    }

    @Published var token: String?
    // Patch #71 — the draft saves continuously (debounced), not only when
    // leaving the page, so the name and code survive a kill as well.
    @Published var name = "" { didSet { scheduleDraftSave() } }
    @Published var language = DylibForgeClient.Language.logos { didSet { scheduleDraftSave() } }
    @Published var code = "" { didSet { scheduleDraftSave() } }
    @Published var phase: Phase = .idle
    /// Patch #71 — set when a build finishes successfully, so the view asks
    /// "Clear the code?" once.
    @Published var showClearAfterBuild = false
    /// When "اصنع" was tapped (persisted so the card resumes the same
    /// progress after leaving the section) and when the server first
    /// reported "building".
    @Published var startedAt: Date?
    @Published var buildingSince: Date?
    /// Raw server status ("queued" / "building") behind the localized text.
    @Published var lastRawStatus = "queued"
    /// Real GitHub-run stage from the server ("decrypt" / "assemble" /
    /// "encrypt_upload"), when the server reported one.
    @Published var lastStage: String?
    /// When the stage last changed — drives the percent inside its band.
    private var stageSince: Date?
    /// Fraction reached at the last poll — kept for the failure snapshot.
    private var lastFraction: Double = 0
    @Published var notice: String?
    @Published var downloading = false
    @Published var downloadedURL: URL?
    @Published var downloadedDir: URL?
    @Published var downloadedVerified = false

    private var pollTask: Task<Void, Never>?

    private static let jobIDKey = "mirsa.dylibForge.jobID"
    private static let jobNameKey = "mirsa.dylibForge.jobName"
    private static let jobStartedAtKey = "mirsa.dylibForge.jobStartedAt"
    private static let jobBuildingSinceKey = "mirsa.dylibForge.jobBuildingSince"
    private static let durationsKey = "mirsa.dylibForge.durations"
    private static let draftNameKey = "mirsa.dylibForge.draftName"
    private static let draftLanguageKey = "mirsa.dylibForge.draftLanguage"
    private static let draftCodeKey = "mirsa.dylibForge.draftCode"

    var isBusy: Bool {
        switch phase {
        case .submitting, .polling: return true
        default: return false
        }
    }

    /// The name is checked on tap (so an empty name can say so) instead of
    /// disabling the button; the token is registered silently on first use.
    var canBuild: Bool {
        !isBusy
            && (1...DylibForgeClient.maxCodeBytes).contains(DylibForgeClient.codeByteCount(code))
    }

    init() {
        token = DylibForgeToken.load()
        name = UserDefaults.standard.string(forKey: Self.draftNameKey) ?? ""
        if let raw = UserDefaults.standard.string(forKey: Self.draftLanguageKey),
           let lang = DylibForgeClient.Language(rawValue: raw) { language = lang }
        code = UserDefaults.standard.string(forKey: Self.draftCodeKey) ?? ""
        // Resume a build that was still running when the section was left.
        if let jobID = UserDefaults.standard.string(forKey: Self.jobIDKey), token != nil {
            startedAt = UserDefaults.standard.object(forKey: Self.jobStartedAtKey) as? Date
            buildingSince = UserDefaults.standard.object(forKey: Self.jobBuildingSinceKey) as? Date
            phase = .polling(jobID: jobID, status: DylibForgeText.queued)
            startPolling(jobID: jobID)
        }
        if token == nil {
            // No forge token yet: register silently on first use
            // (single-flight across screens). A stored job resumes once
            // registration succeeds.
            Task { [weak self] in
                guard let self else { return }
                guard let t = try? await DylibForgeRegistration.shared.ensureToken() else { return }
                self.token = t
                if let jobID = UserDefaults.standard.string(forKey: Self.jobIDKey) {
                    self.startedAt = UserDefaults.standard.object(forKey: Self.jobStartedAtKey) as? Date
                    self.buildingSince = UserDefaults.standard.object(forKey: Self.jobBuildingSinceKey) as? Date
                    self.phase = .polling(jobID: jobID, status: DylibForgeText.queued)
                    self.startPolling(jobID: jobID)
                }
            }
        }
    }

    deinit { pollTask?.cancel() }

    func saveDraft() {
        UserDefaults.standard.set(name, forKey: Self.draftNameKey)
        UserDefaults.standard.set(language.rawValue, forKey: Self.draftLanguageKey)
        UserDefaults.standard.set(code, forKey: Self.draftCodeKey)
    }

    /// Patch #71 — continuous draft saving: every edit schedules a save
    /// 0.5s out (a pending save is replaced, so typing does not write the
    /// whole code to UserDefaults on every keystroke).
    private var draftSaveTask: Task<Void, Never>?
    private func scheduleDraftSave() {
        draftSaveTask?.cancel()
        draftSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.saveDraft()
        }
    }

    /// Patch #71 — the Clear button: name and code go together (and the
    /// saved draft is cleared with them).
    func clearDraft() {
        name = ""
        code = ""
        draftSaveTask?.cancel()
        saveDraft()
    }

    /// Patch #71 — the post-build question: only the code goes, the name
    /// stays for the next build.
    func clearCode() {
        code = ""
        draftSaveTask?.cancel()
        saveDraft()
    }

    private func clearStoredJob() {
        UserDefaults.standard.removeObject(forKey: Self.jobIDKey)
        UserDefaults.standard.removeObject(forKey: Self.jobNameKey)
        UserDefaults.standard.removeObject(forKey: Self.jobStartedAtKey)
        UserDefaults.standard.removeObject(forKey: Self.jobBuildingSinceKey)
    }

    /// Mean duration of the last successful builds on this device (last 10),
    /// default 5 min with no history. Drives the percent bands and the ETA.
    var averageDuration: TimeInterval {
        let list = (UserDefaults.standard.array(forKey: Self.durationsKey) as? [Double] ?? [])
            .filter { $0 > 5 && $0 < 900 }
        guard !list.isEmpty else { return ForgeBuildProgress.defaultAverage }
        return list.reduce(0, +) / Double(list.count)
    }

    private func recordDuration(_ seconds: TimeInterval) {
        guard seconds > 5 && seconds < 900 else { return }
        var list = (UserDefaults.standard.array(forKey: Self.durationsKey) as? [Double] ?? [])
        list.append(seconds)
        UserDefaults.standard.set(Array(list.suffix(10)), forKey: Self.durationsKey)
    }

    /// Current card progress for a given clock time (the view ticks every second).
    func progress(now: Date) -> ForgeBuildProgress {
        switch phase {
        case .polling:
            return ForgeBuildProgress.current(rawStatus: lastRawStatus, stage: lastStage, startedAt: startedAt,
                                              buildingSince: buildingSince, stageSince: stageSince, average: averageDuration, now: now)
        case .ready:
            return ForgeBuildProgress.current(rawStatus: "ready", startedAt: startedAt,
                                              buildingSince: buildingSince, average: averageDuration, now: now)
        case .failed(_, _, let step, _):
            let elapsed = startedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0
            return ForgeBuildProgress.failed(at: step, fraction: lastFraction, elapsed: elapsed)
        default:
            return ForgeBuildProgress(step: .sent, fraction: 0, elapsed: 0, remaining: nil, isFailed: false)
        }
    }

    // MARK: Build

    func build() async {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { notice = DylibForgeText.nameEmpty; return }
        guard DylibForgeClient.isValidName(name) else { notice = DylibForgeText.nameInvalid; return }
        // Auto-add the UIKit + Foundation imports for Logos / Obj-C when the
        // code lacks them, so the build never fails on a missing import. The
        // editor shows exactly what is sent, so compiler line numbers match.
        let normalized = DylibForgeClient.ensureImports(code: code, language: language)
        if normalized != code { code = normalized }
        let bytes = DylibForgeClient.codeByteCount(code)
        guard bytes >= 1 else { notice = DylibForgeText.codeEmpty; return }
        guard bytes <= DylibForgeClient.maxCodeBytes else { notice = DylibForgeText.codeTooBig(DylibForgeClient.maxCodeBytes); return }
        notice = nil
        stopPolling()
        endDownloadedFile()
        saveDraft()
        phase = .submitting
        do {
            // First use registers silently (single-flight); a stored token
            // is reused and no registration happens at all.
            let token = try await DylibForgeRegistration.shared.ensureToken()
            self.token = token
            let jobID = try await submitWithRecovery(token: token)
            UserDefaults.standard.set(jobID, forKey: Self.jobIDKey)
            UserDefaults.standard.set(name, forKey: Self.jobNameKey)
            startedAt = Date()
            buildingSince = nil
            lastRawStatus = "queued"
            lastStage = nil
            stageSince = nil
            lastFraction = 0
            UserDefaults.standard.set(startedAt, forKey: Self.jobStartedAtKey)
            UserDefaults.standard.removeObject(forKey: Self.jobBuildingSinceKey)
            phase = .polling(jobID: jobID, status: DylibForgeText.queued)
            startPolling(jobID: jobID)
        } catch {
            applySubmitFailure(error)
        }
    }

    /// Submits once; a 401 drops the stored token, re-registers once and
    /// retries the submit once with the fresh token.
    private func submitWithRecovery(token: String) async throws -> String {
        do {
            return try await DylibForgeClient.submit(code: code, name: name, language: language, token: token)
        } catch let f as DylibForgeClient.Failure {
            guard case .unauthorized = f else { throw f }
            let fresh = try await recoverToken()
            return try await DylibForgeClient.submit(code: code, name: name, language: language, token: fresh)
        }
    }

    /// Drops a rejected forge token and re-registers (single-flight) to get
    /// the same token back. The server returns the same token, so in-flight
    /// jobs keep their owner and quota.
    private func recoverToken() async throws -> String {
        DylibForgeToken.delete()
        token = nil
        let fresh = try await DylibForgeRegistration.shared.ensureToken()
        token = fresh
        return fresh
    }

    private func applySubmitFailure(_ error: Error) {
        if let f = error as? DylibForgeClient.Failure {
            phase = .error(f.localizedDescription)
        } else {
            phase = .error(DylibForgeText.networkError)
        }
    }

    // MARK: Polling (every ~5s until ready/failed; no server cancel API)

    func resumePolling(jobID: String) {
        guard token != nil else { return }
        phase = .polling(jobID: jobID, status: DylibForgeText.queued)
        startPolling(jobID: jobID)
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        if case .polling(let jobID, _) = phase { phase = .stopped(jobID: jobID) }
    }

    private func startPolling(jobID: String) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            var recoveredOnce = false
            while !Task.isCancelled {
                do {
                    guard let token = self.token else { break }
                    let st = try await DylibForgeClient.status(jobID: jobID, token: token)
                    // The token works — a later 401 may recover once more.
                    recoveredOnce = false
                    if self.applyStatus(st) { break }
                } catch {
                    if Task.isCancelled { break }
                    // The stored forge token was rejected: drop it,
                    // re-register once and keep polling with the fresh token.
                    if let f = error as? DylibForgeClient.Failure, case .unauthorized = f, !recoveredOnce {
                        recoveredOnce = true
                        do {
                            _ = try await self.recoverToken()
                            continue
                        } catch {
                            self.phase = .error((error as? DylibForgeClient.Failure)?.localizedDescription ?? DylibForgeText.registrationUnavailable)
                            self.clearStoredJob()
                            break
                        }
                    }
                    if self.applyPollFailure(error) { break }
                    // Transient failure (network/server): keep polling; the
                    // notice says so, the next cycle retries.
                    self.notice = (error as? DylibForgeClient.Failure)?.localizedDescription
                        ?? DylibForgeText.networkError
                }
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
            }
        }
    }

    /// Applies one status answer. Returns true when the job reached a
    /// terminal state (poll loop stops).
    private func applyStatus(_ st: DylibForgeClient.StatusResponse) -> Bool {
        let status = st.status.lowercased()
        if status == "ready" || status == "succeeded" || status == "done" || st.downloadURL != nil {
            guard let url = st.downloadURL, let sha = st.sha256, let size = st.size else {
                phase = .error(DylibForgeText.networkError)
                notice = nil
                clearStoredJob()
                return true
            }
            let name = UserDefaults.standard.string(forKey: Self.jobNameKey) ?? ""
            phase = .ready(ReadyInfo(jobID: st.jobID, name: name, downloadURL: url,
                                     sha256: sha.lowercased(), size: size,
                                     architectures: st.architectures ?? [], log: st.buildLog))
            // Patch #71 — the build finished: ask once whether to clear the code.
            showClearAfterBuild = true
            if let start = startedAt { recordDuration(Date().timeIntervalSince(start)) }
            notice = nil
            clearStoredJob()
            return true
        }
        if status == "failed" || status == "error" || st.error != nil {
            let now = Date()
            let current = ForgeBuildProgress.current(rawStatus: lastRawStatus, stage: lastStage, startedAt: startedAt,
                                                     buildingSince: buildingSince, stageSince: stageSince, average: averageDuration, now: now)
            lastFraction = current.fraction
            let errorLine = st.buildLog.flatMap { ForgeBuildLog.firstErrorLine(ForgeBuildLog.sanitize($0)) }
            phase = .failed(message: st.error ?? DylibForgeText.failed, log: st.buildLog,
                            step: current.step, errorLine: errorLine)
            notice = nil
            clearStoredJob()
            return true
        }
        lastRawStatus = status
        if status == "building", buildingSince == nil {
            buildingSince = Date()
            UserDefaults.standard.set(buildingSince, forKey: Self.jobBuildingSinceKey)
        }
        if st.stage != lastStage { lastStage = st.stage; stageSince = Date() }
        let current = ForgeBuildProgress.current(rawStatus: status, stage: st.stage, startedAt: startedAt,
                                                 buildingSince: buildingSince, stageSince: stageSince, average: averageDuration, now: Date())
        lastFraction = current.fraction
        phase = .polling(jobID: st.jobID,
                         status: status == "building" ? DylibForgeText.buildingStatus : DylibForgeText.queued)
        return false
    }

    /// Applies a polling error. Returns true when the loop must stop
    /// (terminal: 401 / 404 / 429); anything else retries next cycle.
    private func applyPollFailure(_ error: Error) -> Bool {
        guard let f = error as? DylibForgeClient.Failure else { return false }
        switch f {
        case .unauthorized:
            phase = .error(DylibForgeText.registrationUnavailable)
            notice = nil
            clearStoredJob()
            return true
        case .jobNotFound:
            phase = .error(DylibForgeText.jobNotFound)
            notice = nil
            clearStoredJob()
            return true
        case .dailyLimit:
            phase = .error(DylibForgeText.dailyLimit)
            notice = nil
            clearStoredJob()
            return true
        default:
            return false
        }
    }

    // MARK: Download (URLSession download task + sha256/size verification)

    /// Downloads + verifies the ready dylib when it isn't already; true when
    /// a verified file is available. The ready card's buttons call this so a
    /// tap never needs a prior explicit download.
    @discardableResult
    func ensureDownloaded() async -> Bool {
        if downloadedURL != nil, downloadedVerified { return true }
        await downloadDylib()
        return downloadedURL != nil && downloadedVerified
    }

    func downloadDylib() async {
        guard case .ready(let info) = phase, let token else { return }
        downloading = true
        defer { downloading = false }
        notice = nil
        do {
            try await attemptDownload(info: info, token: token)
        } catch let f as DylibForgeClient.Failure {
            // The stored forge token was rejected: drop it, re-register once
            // and retry the download once with the fresh token.
            if case .unauthorized = f {
                do {
                    let fresh = try await recoverToken()
                    guard case .ready(let info) = phase else { return }
                    try await attemptDownload(info: info, token: fresh)
                } catch {
                    notice = (error as? DylibForgeClient.Failure)?.localizedDescription ?? ForgeChatText.dlFailed
                }
            } else {
                notice = f.localizedDescription
            }
        } catch {
            notice = ForgeChatText.dlFailed
        }
    }

    private func attemptDownload(info: ReadyInfo, token: String) async throws {
        let tmp = try await DylibForgeClient.download(url: info.downloadURL, token: token)
        let data = try Data(contentsOf: tmp)
        let hash = DylibForgeClient.sha256Hex(data)
        guard Int64(data.count) == info.size, hash == info.sha256.lowercased() else {
            throw DylibForgeClient.Failure.downloadMismatch
        }
        endDownloadedFile()
        let dir = try MirsaManagedTmp.begin("dylib-forge")
        let fileName = (info.name.isEmpty ? "MirsaUserLibrary" : info.name) + ".dylib"
        let dest = dir.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        downloadedDir = dir
        downloadedURL = dest
        downloadedVerified = true
    }

    /// Ends the downloaded file's managed-tmp lease (used when a new download
    /// replaces it, when a new build starts, and when the inject sheet reports
    /// that nobody took the file).
    func endDownloadedFile() {
        if let dir = downloadedDir { MirsaManagedTmp.end(dir) }
        downloadedDir = nil
        downloadedURL = nil
        downloadedVerified = false
    }
}

// MARK: - View
//
// Solid cards in Mirsa's violet identity (`.mirsaCard(tint: accent)`), little
// glass: no extra materials, no glass effects — the cards are the solid
// surface, like the rest of the Tools sections.

struct DylibForgeView: View {
    @StateObject private var model = DylibForgeModel()
    @State private var injectFile: ForgeShareItem?
    @State private var shareFile: URL?
    @State private var copiedLog = false
    // Patch #71 — the Clear button's confirmation (name + code together).
    @State private var confirmClearDraft = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MirsaSpacing.m) {
                MirsaPageHeader(title: DylibForgeText.tab, subtitle: DylibForgeText.subtitle) {}

                formCard

                if case .submitting = model.phase {
                    submittingCard
                }
                if case .polling(let jobID, let status) = model.phase {
                    statusCard(jobID: jobID, status: status)
                }
                if case .stopped(let jobID) = model.phase {
                    stoppedCard(jobID: jobID)
                }
                if case .ready(let info) = model.phase {
                    readyCard(info)
                }
                if case .failed(let message, let log, let step, let errorLine) = model.phase {
                    failedCard(message: message, log: log, step: step, errorLine: errorLine)
                }
                if case .error(let message) = model.phase {
                    errorCard(message: message)
                }

                if let notice = model.notice {
                    Text(notice)
                        .font(MirsaFont.caption)
                        .foregroundStyle(MirsaPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                Text(DylibForgeText.safetyNote)
                    .font(MirsaFont.caption)
                    .foregroundStyle(MirsaPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, MirsaSpacing.page)
            .padding(.top, MirsaSpacing.s)
        }
        .mirsaDockClearance()
        .onDisappear { model.saveDraft() }
        // Patch #71 — Clear (name + code together) with confirmation.
        .confirmationDialog(DylibForgeText.clearDraftTitle, isPresented: $confirmClearDraft, titleVisibility: .visible) {
            Button(DylibForgeText.clear, role: .destructive) { model.clearDraft() }
            Button(DylibForgeText.keep, role: .cancel) {}
        } message: {
            Text(DylibForgeText.clearDraftNote)
        }
        // Patch #71 — after a successful build, ask once whether to clear
        // the code (the name stays for the next build).
        .alert(DylibForgeText.clearCodeTitle, isPresented: $model.showClearAfterBuild) {
            Button(DylibForgeText.clear, role: .destructive) { model.clearCode() }
            Button(DylibForgeText.keep, role: .cancel) {}
        } message: {
            Text(DylibForgeText.clearCodeNote)
        }
        .sheet(item: $injectFile) { item in
            ForgeChatInjectSheet(file: item.url) { keep in
                // Another owner took the file (the attach sheet snapshots it);
                // otherwise the managed-tmp lease ends with the file.
                if !keep { model.endDownloadedFile() }
            }
        }
        .sheet(item: Binding(get: { shareFile.map { ForgeShareItem(url: $0) } },
                             set: { if $0 == nil { shareFile = nil } })) { item in
            ForgeChatShare(url: item.url)
        }
    }

    // MARK: Form

    private var formCard: some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            Text(DylibForgeText.name)
                .font(MirsaFont.cardTitle)
            TextField(DylibForgeText.namePlaceholder, text: $model.name)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(10)
                .background(MirsaPalette.row)
                .cornerRadius(MirsaRadius.s)
                .accessibilityIdentifier("dylib-forge-name")
            Text(DylibForgeText.nameHint)
                .font(MirsaFont.caption)
                .foregroundStyle(MirsaPalette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            Text(DylibForgeText.language)
                .font(MirsaFont.cardTitle)
            Picker(DylibForgeText.language, selection: $model.language) {
                ForEach(DylibForgeClient.Language.allCases) { lang in
                    Text(lang.label).tag(lang)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("dylib-forge-language")

            Text(DylibForgeText.code)
                .font(MirsaFont.cardTitle)
            // Patch #71 — two small buttons above the code field: Paste from
            // the clipboard, and Clear (with confirmation, name + code together).
            HStack(spacing: MirsaSpacing.s) {
                Button {
                    if let pasted = UIPasteboard.general.string, !pasted.isEmpty {
                        if model.code.isEmpty { model.code = pasted }
                        else { model.code += (model.code.hasSuffix("\n") ? "" : "\n") + pasted }
                    }
                } label: {
                    Label(DylibForgeText.paste, systemImage: "doc.on.clipboard")
                        .font(MirsaFont.button)
                }
                .buttonStyle(.mirsaSecondary)
                .disabled((UIPasteboard.general.string ?? "").isEmpty)
                Button {
                    confirmClearDraft = true
                } label: {
                    Label(DylibForgeText.clear, systemImage: "trash")
                        .font(MirsaFont.button)
                }
                .buttonStyle(.mirsaSecondary)
                .disabled(model.name.isEmpty && model.code.isEmpty)
                Spacer()
            }
            TextEditor(text: $model.code)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 260)
                .scrollContentBackground(.hidden)
                .background(MirsaPalette.row)
                .cornerRadius(MirsaRadius.s)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("dylib-forge-code")
            HStack {
                Text(DylibForgeText.codePlaceholder)
                    .font(MirsaFont.caption)
                    .foregroundStyle(MirsaPalette.textTertiary)
                Spacer()
                Text("\(DylibForgeClient.codeByteCount(model.code)) / \(DylibForgeClient.maxCodeBytes)")
                    .font(MirsaFont.caption)
                    .foregroundStyle(MirsaPalette.textTertiary)
                    .monospacedDigit()
            }

            Button {
                Task { await model.build() }
            } label: {
                if case .submitting = model.phase {
                    ProgressView().tint(.white)
                } else {
                    Text(DylibForgeText.build)
                }
            }
            .buttonStyle(.mirsaPrimary)
            .frame(maxWidth: .infinity)
            .disabled(!model.canBuild)
            .accessibilityIdentifier("dylib-forge-build")
        }
        .padding(MirsaSpacing.card)
        .mirsaCard(tint: MirsaPalette.accent)
    }

    // MARK: Status

    private var submittingCard: some View {
        HStack(spacing: MirsaSpacing.s) {
            ProgressView()
            Text(DylibForgeText.building)
                .font(MirsaFont.cardTitle)
        }
        .padding(MirsaSpacing.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mirsaCard(tint: MirsaPalette.accent)
    }

    private func statusCard(jobID: String, status: String) -> some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { timeline in
            let progress = model.progress(now: timeline.date)
            VStack(alignment: .leading, spacing: MirsaSpacing.s) {
                HStack(spacing: MirsaSpacing.s) {
                    Text(progress.step.title)
                        .font(MirsaFont.cardTitle)
                    Spacer()
                    Text("\(Int((progress.fraction * 100).rounded()))%")
                        .font(MirsaFont.secondary)
                        .monospacedDigit()
                    Text(shortJobID(jobID))
                        .font(MirsaFont.caption)
                        .foregroundStyle(MirsaPalette.textTertiary)
                        .textSelection(.enabled)
                }
                ProgressView(value: progress.fraction)
                    .tint(MirsaPalette.accent)
                    .accessibilityIdentifier("dylib-forge-progress-bar")
                ForEach(ForgeBuildStep.allCases, id: \.self) { step in
                    stepRow(step: step, progress: progress)
                }
                HStack(spacing: MirsaSpacing.xs) {
                    Text(ForgeBuildProgress.elapsedLabel)
                        .font(MirsaFont.caption)
                        .foregroundStyle(MirsaPalette.textTertiary)
                    Text(ForgeBuildProgress.elapsedText(progress.elapsed))
                        .font(MirsaFont.secondary)
                        .monospacedDigit()
                    Spacer()
                    if let remaining = progress.remaining {
                        Text(ForgeBuildProgress.remainingText(remaining))
                            .font(MirsaFont.secondary)
                            .foregroundStyle(MirsaPalette.textSecondary)
                    }
                }
                Text(DylibForgeText.stopFollowingNote)
                    .font(MirsaFont.caption)
                    .foregroundStyle(MirsaPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(DylibForgeText.stopFollowing) { model.stopPolling() }
                    .buttonStyle(.mirsaSecondary)
            }
            .padding(MirsaSpacing.card)
            .mirsaCard(tint: MirsaPalette.accent)
        }
        .accessibilityIdentifier("dylib-forge-progress-card")
    }

    private func stepRow(step: ForgeBuildStep, progress: ForgeBuildProgress) -> some View {
        let done = step.rawValue < progress.step.rawValue
        let current = step == progress.step && !progress.isFailed
        return HStack(spacing: MirsaSpacing.xs) {
            if done {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(MirsaPalette.success)
            } else if current {
                ProgressView().controlSize(.mini).tint(MirsaPalette.accent)
            } else {
                Image(systemName: "circle")
                    .foregroundStyle(MirsaPalette.textTertiary)
            }
            Text(step.title)
                .font(MirsaFont.secondary)
                .foregroundStyle(done ? MirsaPalette.textSecondary : (current ? MirsaPalette.textPrimary : MirsaPalette.textTertiary))
            Spacer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(step.title)
    }

    private func stoppedCard(jobID: String) -> some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            HStack(spacing: MirsaSpacing.s) {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(MirsaPalette.warning)
                Text(DylibForgeText.job)
                    .font(MirsaFont.cardTitle)
                Spacer()
                Text(shortJobID(jobID))
                    .font(MirsaFont.caption)
                    .foregroundStyle(MirsaPalette.textTertiary)
                    .textSelection(.enabled)
            }
            Text(DylibForgeText.stopFollowingNote)
                .font(MirsaFont.caption)
                .foregroundStyle(MirsaPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(DylibForgeText.resumeFollowing) { model.resumePolling(jobID: jobID) }
                .buttonStyle(.mirsaPrimary)
        }
        .padding(MirsaSpacing.card)
        .mirsaCard(tint: MirsaPalette.accent)
    }

    // MARK: Ready / failed / error

    private func readyCard(_ info: DylibForgeModel.ReadyInfo) -> some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            HStack(spacing: MirsaSpacing.xs) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(MirsaPalette.success)
                Text(DylibForgeText.ready)
                    .font(MirsaFont.cardTitle)
                Spacer()
                Text(info.name)
                    .font(MirsaFont.secondary)
                    .foregroundStyle(MirsaPalette.textSecondary)
                    .lineLimit(1)
            }
            detailRow(DylibForgeText.size,
                      ByteCountFormatter.string(fromByteCount: info.size, countStyle: .file))
            if !info.architectures.isEmpty {
                detailRow(DylibForgeText.architectures, info.architectures.joined(separator: ", "))
            }
            HStack(spacing: MirsaSpacing.xs) {
                Text("SHA-256")
                    .font(MirsaFont.caption)
                    .foregroundStyle(MirsaPalette.textTertiary)
                Text(shortHash(info.sha256))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(MirsaPalette.textSecondary)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }

            if model.downloading {
                HStack(spacing: MirsaSpacing.s) {
                    ProgressView()
                    Text(DylibForgeText.verifying)
                        .font(MirsaFont.secondary)
                }
            } else if let url = model.downloadedURL, model.downloadedVerified {
                HStack(spacing: MirsaSpacing.xs) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(MirsaPalette.success)
                    Text(url.lastPathComponent)
                        .font(MirsaFont.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("·")
                        .foregroundStyle(MirsaPalette.textTertiary)
                    Text(DylibForgeText.downloadedVerified)
                        .font(MirsaFont.caption)
                        .foregroundStyle(MirsaPalette.textSecondary)
                }
            }

            Button {
                Task { await model.downloadDylib() }
            } label: {
                Text(DylibForgeText.download)
            }
            .buttonStyle(.mirsaPrimary)
            .frame(maxWidth: .infinity)
            .disabled(model.downloading)
            .accessibilityIdentifier("dylib-forge-download")

            Button(DylibForgeText.useInSigning) {
                Task {
                    guard await model.ensureDownloaded(), let url = model.downloadedURL else { return }
                    injectFile = ForgeShareItem(url: url)
                }
            }
            .buttonStyle(.mirsaSecondary)
            .frame(maxWidth: .infinity)
            .disabled(model.downloading)
            .accessibilityIdentifier("dylib-forge-use-in-signing")

            Button(DylibForgeText.share) {
                Task {
                    guard await model.ensureDownloaded(), let url = model.downloadedURL else { return }
                    shareFile = url
                }
            }
            .buttonStyle(.mirsaSecondary)
            .frame(maxWidth: .infinity)
            .disabled(model.downloading)
            .accessibilityIdentifier("dylib-forge-share")

            if let log = info.log, !log.isEmpty {
                logView(log)
            }
        }
        .padding(MirsaSpacing.card)
        .mirsaCard(tint: MirsaPalette.accent)
    }

    private func failedCard(message: String, log: String?, step: ForgeBuildStep, errorLine: String?) -> some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            HStack(spacing: MirsaSpacing.xs) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(MirsaPalette.danger)
                Text(DylibForgeText.failed)
                    .font(MirsaFont.cardTitle)
            }
            Text(ForgeBuildProgress.failedAt(step: step))
                .font(MirsaFont.secondary)
                .foregroundStyle(MirsaPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(MirsaFont.secondary)
                .foregroundStyle(MirsaPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let errorLine, !errorLine.isEmpty {
                VStack(alignment: .leading, spacing: MirsaSpacing.xs) {
                    Text(ForgeBuildProgress.errorLineTitle)
                        .font(MirsaFont.cardTitle)
                    Text(errorLine)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(MirsaPalette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(MirsaSpacing.s)
                .background(MirsaPalette.row)
                .cornerRadius(MirsaRadius.s)
            }
            Text(DylibForgeText.draftKept)
                .font(MirsaFont.caption)
                .foregroundStyle(MirsaPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let log, !log.isEmpty {
                logView(log)
            }
        }
        .padding(MirsaSpacing.card)
        .mirsaCard(tint: MirsaPalette.danger)
    }

    private func errorCard(message: String) -> some View {
        HStack(spacing: MirsaSpacing.xs) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(MirsaPalette.warning)
            Text(message)
                .font(MirsaFont.secondary)
                .foregroundStyle(MirsaPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(MirsaSpacing.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mirsaCard(tint: MirsaPalette.warning)
    }

    private func logView(_ log: String) -> some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.xs) {
            HStack {
                Text(DylibForgeText.buildLog)
                    .font(MirsaFont.cardTitle)
                Spacer()
                Button(DylibForgeText.copyLog) {
                    UIPasteboard.general.string = log
                    copiedLog = true
                }
                .buttonStyle(.mirsaSecondary)
                .controlSize(.small)
            }
            TextEditor(text: .constant(log))
                .font(.system(.caption, design: .monospaced))
                .frame(minHeight: 180)
                .scrollContentBackground(.hidden)
                .background(MirsaPalette.row)
                .cornerRadius(MirsaRadius.s)
                .textSelection(.enabled)
                .accessibilityIdentifier("dylib-forge-build-log")
            if copiedLog {
                Text(DylibForgeText.copied)
                    .font(MirsaFont.caption)
                    .foregroundStyle(MirsaPalette.success)
            }
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(MirsaFont.caption)
                .foregroundStyle(MirsaPalette.textTertiary)
            Spacer()
            Text(value)
                .font(MirsaFont.secondary)
                .foregroundStyle(MirsaPalette.textPrimary)
                .lineLimit(1)
        }
    }

    private func shortJobID(_ id: String) -> String {
        id.count > 12 ? String(id.prefix(8)) + "…" : id
    }

    private func shortHash(_ hash: String) -> String {
        hash.count > 24 ? String(hash.prefix(16)) + "…" : hash
    }
}
