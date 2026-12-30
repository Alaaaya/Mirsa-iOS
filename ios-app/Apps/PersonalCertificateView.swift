import SwiftUI
import UniformTypeIdentifiers
import Security
import CryptoKit
import AirliftFFI

@_silgen_name("al_ipa_editor_run")
private func personalEditorRun(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("al_ipa_editor_run_progress")
private func personalEditorRunProgress(_ request: UnsafePointer<CChar>,
    _ callback: @convention(c) (UnsafeMutableRawPointer?, UInt64, UInt64) -> Int32,
    _ context: UnsafeMutableRawPointer?) -> UnsafeMutablePointer<CChar>?

private final class PersonalSigningCallback {
    let control: PersonalSigningControl
    let report: (PersonalSigningEvent) -> Void
    init(control: PersonalSigningControl, report: @escaping (PersonalSigningEvent) -> Void) {
        self.control = control; self.report = report
    }
}


@_silgen_name("al_personal_p12_import")
private func personalP12Import(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

struct PersonalProfileVerification: Codable, Equatable {
    struct Warning: Codable, Equatable {
        let code: String
        let message: String
        let profile_index: Int?
    }
    let profile_verification: String
    var device_authorization: String? = nil
    let warnings: [Warning]
    var isVerified: Bool { profile_verification == "verified" && warnings.isEmpty }
    static let unknown = PersonalProfileVerification(profile_verification: "unverified", warnings: [
        Warning(code: "profile_cms_unverified", message: "ما قدرنا نتحقق من توقيع Apple على البروفايل. فيك تكمّل، بس هاد مو تأكيد لصلاحيته. iOS بيفحصه كمان وقت التثبيت.", profile_index: nil)
    ])
    static func parse(_ result: [String: Any]) -> Self {
        guard let status = result["profile_verification"] as? String,
              ["verified", "unverified"].contains(status),
              let values = result["warnings"] as? [[String: Any]] else { return .unknown }
        let warnings = values.compactMap { value -> Warning? in
            guard let code = value["code"] as? String, let message = value["message"] as? String, !message.isEmpty else { return nil }
            return Warning(code: code, message: code == "entitlements_dropped" ? ((value["bundle_id"] as? String).map { $0 + " · " } ?? "") + message : message, profile_index: value["profile_index"] as? Int)
        }
        guard warnings.count == values.count else { return .unknown }
        if status != "verified" && warnings.isEmpty { return .unknown }
        return Self(profile_verification: status, device_authorization: result["device_authorization"] as? String, warnings: warnings)
    }
    var warningText: String { warnings.map(Self.localizedWarning).joined(separator: "\n") }
    static func localizedWarning(_ warning: Warning) -> String {
        if warning.code == "omitted_profile_not_installed" {
            return PersonalProfileOmissionText.deviceWarning(AppLanguageStore.snapshot)
        }
        if warning.code == "encryption_accepted" {
            return PersonalEncryptionWarning.localized(AppLanguageStore.snapshot, [
                "Encrypted code was kept unchanged. Signing does not decrypt it; installation or launch may fail.",
                "الكود المشفّر بقي متل ما هو. التوقيع ما بيفك التشفير؛ التثبيت أو فتح التطبيق ممكن يفشل.",
                "کۆدی ڕەمزکراو نەگۆڕاوە. واژۆکردن ڕەمز ناکاتەوە؛ دامەزراندن یان کردنەوە لەوانەیە شکست بهێنێت.",
                "Koda şîfrekirî neguherî. Îmzekirin şîfreyê venake; dibe ku sazkirin an vekirin têk biçe."
            ])
        }
        guard warning.code == "entitlements_dropped" else { return warning.message }
        let title: String
        switch AppLanguageStore.shared.current {
        case .english: title = "Compatibility mode removed unsupported entitlements; related features may not work."
        case .german: title = "Der Kompatibilitätsmodus hat nicht unterstützte Entitlements entfernt; zugehörige Funktionen funktionieren eventuell nicht."
        case .arabic: title = "وضع التوافق حذف صلاحيات مو مدعومة؛ الميزات المرتبطة فيها ممكن ما تشتغل."
        case .sorani: title = "دۆخی گونجان دەسەڵاتە پشتگیرینەکراوەکانی سڕییەوە؛ تایبەتمەندییە پەیوەندیدارەکان لەوانەیە کار نەکەن."
        case .kurmanji: title = "Moda lihevhatinê destûrên bê piştgirî rakirin; dibe ku taybetmendiyên girêdayî wan nexebitin."
        }
        return title + "\n" + warning.message
    }
}

// Separate from Apple ID storage and its handover/export/wipe operations.
enum PersonalIdentityVault {
    private static let service = "com.alaa.mirsa.personal-signing"
    struct Material: Codable { let p12: Data; let password: String; let profile: Data; var verification: PersonalProfileVerification? = nil }
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "identity"]
    }
    struct SavedIdentity: Identifiable {
        let id: String
        let material: Material
        let name: String
        let teamID: String
        let bundleID: String
        let expiry: Date?
        let profileType: String
        let verification: PersonalProfileVerification
        let entitlements: [String: Any]
        let devices: [String]
    }
    private struct Entry: Codable { let id: String; let material: Material }
    private struct Collection: Codable { var entries: [Entry]; var selected: String? }
    private static func collection() throws -> Collection {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return Collection(entries: [], selected: nil) }
        guard status == errSecSuccess, let data = value as? Data else {
            throw SideloadError.message(tr5("Unlock your iPhone to use your certificates.", "افتح قفل الآيفون لتقدر تستخدم شهاداتك.", de: "Entsperre dein iPhone, um deine Zertifikate zu verwenden.", ckb: "ئایفۆنەکەت بکەرەوە بۆ بەکارهێنانی بڕوانامەکانت.", kmr: "Ji bo bikaranîna sertîfîkayên xwe kilîta iPhone vekin."))
        }
        if let list = try? JSONDecoder().decode(Collection.self, from: data) { return list }
        let legacy = try JSONDecoder().decode(Material.self, from: data)
        return Collection(entries: [Entry(id: "legacy", material: legacy)], selected: "legacy")
    }
    private static func store(_ list: Collection) throws {
        let data = try JSONEncoder().encode(list)
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            changes.forEach { q[$0.key] = $0.value }
            q[kSecAttrSynchronizable as String] = false
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SideloadError.message("ما قدرت احفظ الشهادة بأمان.") }
    }
    static func load() throws -> Material? {
        let list = try collection()
        return list.entries.first(where: { $0.id == list.selected })?.material ?? list.entries.first?.material
    }
    /// An absent saved preference must not silently choose the first of several certificates.
    static func explicitSelectedID() throws -> String? { try collection().selected }
    static func selectedID() throws -> String? {
        let list = try collection()
        return list.selected ?? list.entries.first?.id
    }
    static func select(_ id: String) throws {
        var list = try collection()
        guard list.entries.contains(where: { $0.id == id }) else { throw SideloadError.message("الشهادة مو موجودة.") }
        list.selected = id
        try store(list)
    }
    static func save(_ material: Material) throws {
        var material = material
        material.verification = PersonalProfileVerification.parse(try importResult(material))
        var list = try collection()
        if let existing = list.entries.first(where: { $0.material.p12 == material.p12 && $0.material.profile == material.profile }) {
            list.entries.removeAll { $0.id == existing.id }
            list.entries.append(Entry(id: existing.id, material: material))
            // #48: the default stays fixed once chosen. Re-importing the same
            // certificate does not move it; only the first certificate
            // (nothing selected yet) becomes the default.
            if list.selected == nil { list.selected = existing.id }
        } else {
            guard list.entries.count < 30 else { throw SideloadError.message("احذف شهادة قديمة قبل إضافة شهادة جديدة.") }
            let entry = Entry(id: UUID().uuidString, material: material)
            list.entries.append(entry)
            if list.selected == nil { list.selected = entry.id }
        }
        try store(list)
    }
    static func remove(_ id: String) throws {
        var list = try collection()
        list.entries.removeAll { $0.id == id }
        if list.selected == id { list.selected = list.entries.first?.id }
        try store(list)
    }
    static func remove() throws {
        if let id = try selectedID() { try remove(id) }
    }
    static func savedIdentities() throws -> [SavedIdentity] {
        try collection().entries.map { entry in
            let details = try importResult(entry.material)
            return SavedIdentity(id: entry.id, material: entry.material,
                name: PersonalCertificateLabel.name(importDetails: details),
                teamID: details["teamID"] as? String ?? "",
                bundleID: details["bundleID"] as? String ?? "",
                expiry: (details["expiry"] as? Double).map { Date(timeIntervalSince1970: $0) },
                profileType: details["profileType"] as? String ?? "",
                verification: PersonalProfileVerification.parse(details),
                entitlements: details["profileEntitlements"] as? [String: Any] ?? [:],
                devices: details["provisionedDevices"] as? [String] ?? [])
        }
    }
    private static func importResult(_ material: Material) throws -> [String: Any] {
        let request: [String: Any] = [
            "p12": material.p12.base64EncodedString(),
            "password": material.password,
            "profile": material.profile.base64EncodedString()
        ]
        let bytes = try JSONSerialization.data(withJSONObject: request)
        guard let text = String(data: bytes, encoding: .utf8),
              let response = text.withCString({ personalP12Import($0) }) else {
            throw SideloadError.message("P12 importer did not respond.")
        }
        defer { al_string_free(response) }
        let result = try RuntimeOriginalIPA.diagnosticParse(stage: "parse-p12-import-response", file: "<ffi-p12-response>", {
            try JSONSerialization.jsonObject(with: Data(String(cString: response).utf8))
        }) as? [String: Any]
        guard result?["ok"] as? Bool == true,
              let keyText = result?["key"] as? String, let key = Data(base64Encoded: keyText),
              let certText = result?["certificate"] as? String, let cert = Data(base64Encoded: certText) else {
            let messages: [String: (String, String)] = [
                "password": ("P12 password is incorrect, or the file integrity check failed.", "كلمة سر P12 غلط، أو الملف تالف."),
                "no_identity": ("P12 contains no certificate with its matching private key.", "ملف P12 ما فيه شهادة مع مفتاحها الخاص."),
                "multiple_identities": ("Several signing identities match this profile. Export a P12 with only the identity you want.", "في أكتر من شهادة بتطابق هالملف. صدّر P12 فيه الشهادة المطلوبة بس."),
                "encryption": ("This P12 encryption is unsupported. Re-export with AES-256 or legacy 3DES/RC2.", "تشفير ملف P12 مو مدعوم. صدّره من جديد بتشفير AES-256 أو 3DES/RC2."),
                "profile_mismatch": ("No P12 signing identity matches the provisioning profile.", "ولا شهادة بملف P12 بتطابق ملف mobileprovision."),
                "profile": ("Cannot read the provisioning profile or its developer certificates.", "ما قدرت اقرأ ملف mobileprovision أو الشهادات اللي فيه."),
                "key_type": ("Use an RSA signing certificate and its private key.", "استخدم شهادة توقيع RSA مع مفتاحها الخاص."),
                "invalid": ("P12 is damaged or has an unsupported structure.", "ملف P12 تالف أو تركيبته مو مدعومة.")
            ]
            let message = messages[result?["code"] as? String ?? "invalid"] ?? messages["invalid"]!
            throw SideloadError.message(MirsaTr.pick(message.0, message.1))
        }
        _ = key; _ = cert
        return result!
    }
    /// Runs keychain + P12 importer work off the main thread. Listing certificates decodes
    /// every saved P12 through the importer, which froze the screens that opened the list.
    static func offMain<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do { continuation.resume(returning: try work()) } catch { continuation.resume(throwing: error) }
            }
        }
    }
    static func identity(_ material: Material) throws -> (Data, Data) {
        let result = try importResult(material)
        guard let keyText = result["key"] as? String, let key = Data(base64Encoded: keyText),
              let certText = result["certificate"] as? String, let cert = Data(base64Encoded: certText) else {
            throw SideloadError.message("الشهادة غير صالحة.")
        }
        return (key, cert)
    }
}

enum PersonalIconFixer {
    /// Opaque (alpha-free) copies of the app icon PNGs; iOS shows transparent icons on a white/blank tile.
    static func flattenAlpha(app: URL, info: [String: Any]) throws {
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(at: app, includingPropertiesForKeys: [.fileSizeKey])
        for url in files where url.pathExtension.lowercased() == "png" && url.lastPathComponent.hasPrefix("AppIcon") {
            guard (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 <= 8 * 1024 * 1024,
                  let image = UIImage(contentsOfFile: url.path), image.size.width > 0, image.size.width <= 4096 else { continue }
            let format = UIGraphicsImageRendererFormat(); format.opaque = true; format.scale = 1
            let flat = UIGraphicsImageRenderer(size: CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale), format: format).image { ctx in
                UIColor.black.setFill(); ctx.fill(CGRect(origin: .zero, size: ctx.format.bounds.size))
                image.draw(in: CGRect(origin: .zero, size: ctx.format.bounds.size))
            }
            if let png = flat.pngData() { try png.write(to: url, options: .atomic) }
        }
    }
}

/// Encryption status is distinct from malformed/unsupported Mach-O errors.
/// Consent is per operation, never saved. No decryption or encryption-header changes.
struct PersonalEncryptionWarning: Error, Decodable {
    let main_encrypted: Bool
    let embedded_encrypted: Int
    var requiresConsent: Bool { main_encrypted || embedded_encrypted > 0 }
    static func localized(_ language: AppLanguage, _ values: [String]) -> String {
        switch language {
        case .english, .german: return values[0]
        case .arabic: return values[1]
        case .sorani: return values[2]
        case .kurmanji: return values[3]
        }
    }
    static func title(_ language: AppLanguage) -> String {
        localized(language, ["Encryption warning", "تحذير التشفير", "ئاگاداری ڕەمزکردن", "Hişyariya şîfrekirinê"])
    }
    static func proceed(_ language: AppLanguage) -> String {
        localized(language, ["Continue signing", "متابعة التوقيع", "بەردەوامبوون لە واژۆکردن", "Îmzekirinê bidomîne"])
    }
    static func cancel(_ language: AppLanguage) -> String {
        localized(language, ["Cancel", "إلغاء", "پاشگەزبوونەوە", "Betal bike"])
    }
    func message(_ language: AppLanguage) -> String {
        let scope = Self.localized(language, main_encrypted
            ? ["The main app executable contains encrypted code.", "الملف التنفيذي الرئيسي للتطبيق فيه كود مشفّر.", "فایلی سەرەکی ئەپ کۆدی ڕەمزکراوی تێدایە.", "Di pela sereke ya appê de koda şîfrekirî heye."]
            : ["The main executable is not encrypted, but embedded code is.", "الملف التنفيذي الرئيسي مو مشفّر، بس فيه كود مضمّن مشفّر.", "فایلی سەرەکی ڕەمزکراو نییە، بەڵام کۆدی ناوخۆیی ڕەمزکراوە.", "Pela sereke ne şîfrekirî ye, lê koda hundir şîfrekirî ye."])
        return scope + "\n\n" + Self.localized(language, [
            "Signing keeps encrypted code unchanged and does not decrypt it. iOS may reject installation or the app may not launch. Continue anyway?",
            "التوقيع بيخلّي الكود المشفّر متل ما هو وما بيفك التشفير. iOS ممكن يرفض التثبيت أو التطبيق ما يفتح. بدك تكمّل؟",
            "واژۆکردن کۆدی ڕەمزکراو ناگۆڕێت و ڕەمزەکە ناکاتەوە. لەوانەیە iOS دامەزراندن ڕەت بکاتەوە یان ئەپ نەکرێتەوە. بەردەوام دەبیت؟",
            "Îmzekirin koda şîfrekirî naguherîne û şîfreyê venake. Dibe ku iOS sazkirinê red bike an app venebe. Dîsa bidomînî?"
        ])
    }
    @MainActor static func signWithConsent(_ operation: @escaping (Bool) throws -> PersonalCertificateSigner.Result) async throws -> PersonalCertificateSigner.Result {
        let portableMutation = try PortableBackup43Ownership.shared.beginMutation()
        defer { PortableBackup43Ownership.shared.endMutation(portableMutation) }
        do { return try await signOnWorker { try operation(false) } }
        catch let warning as PersonalEncryptionWarning {
            guard await warning.confirm() else {
                PreparedSigningCache.shared.discardAll()
                throw CancellationError()
            }
            try Task.checkCancellation()
            return try await signOnWorker { try operation(true) }
        }
    }
    // The synchronous signer waits for async dictionary work. It must never occupy
    // a Swift cooperative-pool thread while waiting for work on that same pool.
    // As before, an in-progress synchronous signing operation is not cancellable.
    private static func signOnWorker(_ operation: @escaping () throws -> PersonalCertificateSigner.Result) async throws -> PersonalCertificateSigner.Result {
        try await withCheckedThrowingContinuation { continuation in
            // User-triggered work keeps foreground QoS; event coalescing, not
            // demoting signing to efficiency-only work, protects UI delivery.
            DispatchQueue.global(qos: .userInitiated).async {
                do { continuation.resume(returning: try operation()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    @MainActor private func confirm() async -> Bool {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              var controller = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return false }
        while let presented = controller.presentedViewController { controller = presented }
        guard !controller.isBeingDismissed, !(controller is UIAlertController) else { return false }
        let language = AppLanguageStore.snapshot
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: Self.title(language), message: message(language), preferredStyle: .alert)
            alert.view.semanticContentAttribute = .forceLeftToRight
            alert.addAction(UIAlertAction(title: Self.cancel(language), style: .cancel) { _ in continuation.resume(returning: false) })
            alert.addAction(UIAlertAction(title: Self.proceed(language), style: .default) { _ in continuation.resume(returning: true) })
            controller.present(alert, animated: true)
        }
    }
}

/// Exact production-attempt contract. Reads bytes only; never executes package code.
enum PersonalInjectionProof {
    struct Snapshot: Codable {
        var dependencies: [String: [String]]
        var resources: [String: String]
    }
    static var failure: Error {
        SideloadError.message(personalText("The requested additions could not be verified. No IPA was exported.", "ما قدرت أتأكد من الإضافات المطلوبة. ما تم تصدير IPA."))
    }
    struct Attempt: Codable {
        let attemptID: UUID
        let draftRevision: String?
        let selectedComponentIDs: [String]
        let sourceSHA256: String
        let componentSHA256: [String: String]
        let outputSHA256: String
        let installed: Snapshot
        // Optional for backward compatibility with existing retained sidecars.
        var translateToArabic: Bool? = nil
        var mirsaVersion: String? = nil
        var mirsaBuild: String? = nil
    }
    static func revision(_ draft: PersonalProjectDraft) throws -> String {
        var value = draft
        value.appliedTweakIDs = nil // output bookkeeping is not a new signing request
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func sidecar(_ archive: URL) -> URL { archive.appendingPathExtension("mirsa-attempt.json") }
    /// Bind consent-retry preparation to every effective option and exact
    /// selected-component bytes, including callers without a draft revision.
    /// attemptID intentionally prevents reuse by another signing operation.
    static func preparationIdentity(_ options: PersonalProjectOptions, hashes: [String: String]) throws -> String {
        struct Identity: Encodable {
            let options: PersonalProjectOptions
            let components: [String: String]
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(Identity(options: options, components: hashes))
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    static func componentHashes(_ options: PersonalProjectOptions) throws -> [String: String] {
        let sources = options.injections.isEmpty ? options.libraries : options.injections.map { URL(fileURLWithPath: $0.library) }
        var result: [String: String] = [:]
        for (index, source) in sources.enumerated() {
            let id = options.selectedComponentIDs.indices.contains(index) ? options.selectedComponentIDs[index] : String(index)
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: source.path, isDirectory: &dir) else { throw failure }
            if dir.boolValue {
                for file in try files(source) { result[id + "/" + (try relative(file, source))] = try RuntimeOriginalIPA.hash(file) }
            } else { result[id] = try RuntimeOriginalIPA.hash(source) }
        }
        return result
    }
    static func record(_ archive: URL, source: URL, options: PersonalProjectOptions, hashes: [String: String], snapshot: Snapshot, sourceSHA256: String? = nil) throws {
        // Patch #81 (build fix): hoist the throwing hash out of the
        // `Attempt(...)` argument list — `try` inside `??` there failed
        // to resolve (CI 46887196708), same two errors as #79.
        let resolvedSourceSHA256 = try sourceSHA256 ?? RuntimeOriginalIPA.hash(source)
        var record = Attempt(attemptID: options.attemptID, draftRevision: options.draftRevision,
                             selectedComponentIDs: options.selectedComponentIDs,
                             sourceSHA256: resolvedSourceSHA256, componentSHA256: hashes,
                             outputSHA256: try RuntimeOriginalIPA.hash(archive), installed: snapshot)
        record.translateToArabic = options.translateToArabic
        record.mirsaVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        record.mirsaBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        try JSONEncoder().encode(record).write(to: sidecar(archive), options: [.atomic, .completeFileProtection])
    }
    static func verifyRecord(_ archive: URL) throws {
        let record = try JSONDecoder().decode(Attempt.self, from: Data(contentsOf: sidecar(archive)))
        guard try RuntimeOriginalIPA.hash(archive) == record.outputSHA256 else { throw failure }
    }
    static func files(_ app: URL) throws -> [URL] {
        guard let walk = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { throw failure }
        var result: [URL] = []
        for case let url as URL in walk {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw failure }
            if values.isRegularFile == true { result.append(url) }
        }
        return result
    }
    static func relative(_ url: URL, _ app: URL) throws -> String {
        // Foundation enumeration can expand /var to /private/var on Apple
        // platforms. Compare canonical components, never raw prefix lengths.
        let root = app.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let file = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard file.count > root.count, file.starts(with: root) else { throw failure }
        let path = file.dropFirst(root.count).joined(separator: "/")
        guard !path.isEmpty else { throw failure }
        return path
    }
    static func isMachO(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let magic = Array(try handle.read(upToCount: 4) ?? Data())
        return [[0xcf,0xfa,0xed,0xfe], [0xce,0xfa,0xed,0xfe], [0xca,0xfe,0xba,0xbe], [0xbe,0xba,0xfe,0xca]].contains(magic.map(Int.init))
    }
    static func capture(app: URL, options: PersonalProjectOptions) throws -> Snapshot {
        let sources = options.injections.isEmpty ? options.libraries : options.injections.map { URL(fileURLWithPath: $0.library) }
        let soundResources = try SigningSoundStore.appliedResources(in: app)
        if sources.isEmpty { return Snapshot(dependencies: [:], resources: soundResources) }
        // Resolve each file once, not once per component and again per pass.
        // files() rejects symlinks before these canonical paths are captured.
        let all = try files(app).map { file in (file: file, path: try relative(file, app)) }
        var roots = Set<String>(), requestedNames = Set<String>()
        for source in sources {
            let name = source.lastPathComponent
            requestedNames.insert(name)
            let matches = all.filter { item in
                let path = item.path
                return path.contains("/Frameworks/" + name + "/") || path.hasPrefix("Frameworks/" + name + "/") ||
                    path.hasSuffix("/Frameworks/" + name) || path == "Frameworks/" + name
            }
            guard !matches.isEmpty else { throw failure }
            roots.formUnion(matches.map(\.path))
        }
        var deps: [String: [String]] = [:], resources = soundResources
        var linked = Set<String>()
        // Patch #73 (S-4): one FFI call for every Mach-O's loads, instead of
        // one call per binary (hundreds for TikTok). The map is keyed by the
        // same relative path capture() computes below.
        let allLoads = try IPAEditorService.dependenciesAll(in: app)
        for (file, path) in all {
            if file.lastPathComponent == "MirsaLoadOrder.txt" {
                let order = try String(contentsOf: file, encoding: .utf8)
                guard order.hasSuffix("\n") else { throw failure }
                let entries = order.split(separator: "\n").map(String.init)
                guard !entries.isEmpty, Set(entries).count == entries.count else { throw failure }
                let manifestNames = entries.map { $0.split(separator: "/").first.map(String.init) ?? "" }
                let requestedOrder = sources.map(\.lastPathComponent).filter { manifestNames.contains($0) }
                let actualOrder = manifestNames.filter { requestedNames.contains($0) }
                guard actualOrder == requestedOrder else { throw failure }
                for entry in entries {
                    guard !entry.hasPrefix("/"), !entry.split(separator: "/").contains(".."),
                          FileManager.default.fileExists(atPath: file.deletingLastPathComponent().appendingPathComponent(entry).path) else { throw failure }
                    let root = entry.split(separator: "/").first.map(String.init) ?? ""
                    if requestedNames.contains(root) { linked.insert(root) }
                }
                resources[path] = try RuntimeOriginalIPA.hash(file)
            }
            // Reuse parsed Mach-O loads. For absent entries retain the
            // independent magic check: a missing/new binary must fail closed.
            guard let loads = allLoads[path] else {
                guard try !isMachO(file) else { throw failure }
                if roots.contains(path), !path.contains("/_CodeSignature/"),
                   file.lastPathComponent != "Info.plist", file.lastPathComponent != "embedded.mobileprovision" {
                    resources[path] = try RuntimeOriginalIPA.hash(file)
                }
                continue
            }
            let relevant = loads.contains { dep in
                dep.hasSuffix("/MirsaLoader.dylib") || requestedNames.contains { name in dep.hasSuffix("/" + name) || dep.contains("/" + name + "/") }
            }
            if roots.contains(path) || relevant || file.lastPathComponent == "MirsaLoader.dylib" ||
                path.hasSuffix("/CydiaSubstrate.framework/CydiaSubstrate") {
                deps[path] = loads
            }
            if relevant {
                for name in requestedNames where loads.contains(where: { $0.hasSuffix("/" + name) || $0.contains("/" + name + "/") }) { linked.insert(name) }
            }
        }
        for path in resources.keys where path.hasSuffix("/MirsaLoadOrder.txt") || path == "Frameworks/MirsaLoadOrder.txt" {
            let directory = (path as NSString).deletingLastPathComponent
            let owner = (directory as NSString).deletingLastPathComponent
            guard deps.contains(where: { key, loads in
                (key as NSString).deletingLastPathComponent == owner &&
                loads.contains("@loader_path/Frameworks/MirsaLoader.dylib")
            }) else { throw failure }
        }
        guard requestedNames.isSubset(of: linked), !deps.isEmpty else { throw failure }
        return Snapshot(dependencies: deps, resources: resources)
    }
    static func verify(_ snapshot: Snapshot, app: URL) throws {
        // Patch #73 (S-4): one FFI call for every Mach-O's loads, instead of
        // one call per recorded dependency path.
        let allLoads = try IPAEditorService.dependenciesAll(in: app)
        for (path, expected) in snapshot.dependencies {
            guard allLoads[path] == expected else { throw failure }
        }
        for (path, sha) in snapshot.resources {
            guard try RuntimeOriginalIPA.hash(app.appendingPathComponent(path)) == sha else { throw failure }
        }
    }
    /// Prove selected final bytes and Mach-O loads without expanding unrelated
    /// media. Returns nil deliberately: a partial tree is NOT a runtime proof
    /// stage. Translation/background proofs must take their full fallback path.
    /// Requires Rust extract_proof (whole-directory validation, selected CRC).
    static func verifyPacked(_ archive: URL, app: URL, snapshot: Snapshot) throws -> URL? {
        let paths = try SelectiveInjectionProof.paths(dependencies: snapshot.dependencies, resources: snapshot.resources)
        guard !paths.isEmpty else { return nil }
        let stage = try RuntimeOriginalIPA.diagnosticSpan("temp-create-injection-packed-proof-including-registry-lock") { try MirsaManagedTmp.begin("injection-packed-proof") }
        defer { MirsaManagedTmp.end(stage) }
        let root = stage.appendingPathComponent("archive")
        try IPAEditorService.run("extract_proof", input: archive, output: root, order: paths)
        let packed = try IPAEditorService.app(in: root)
        try verifyPackedApp(packed, app: app, snapshot: snapshot)
        return nil
    }
    /// Also used by the shared full final-proof extraction.
    static func verifyPackedApp(_ packed: URL, app: URL, snapshot: Snapshot) throws {
        guard !(try SelectiveInjectionProof.paths(dependencies: snapshot.dependencies, resources: snapshot.resources)).isEmpty else { return }
        let allLoads = try IPAEditorService.dependenciesAll(in: packed)
        try SelectiveInjectionProof.verify(dependencies: snapshot.dependencies, resources: snapshot.resources,
            signedApp: app, packedApp: packed, hash: RuntimeOriginalIPA.hash,
            loads: { file in
                guard let loads = allLoads[try relative(file, packed)] else { throw failure }
                return loads
            })
    }
}

/// One prepared app kept across the encryption-consent retry, so an
/// encrypted app is prepared (extract + translate + inject) once, not
/// twice. Single slot, 10-minute expiry; a new store evicts the old stage.
/// The stage is handed over before signing starts, so it is never a signed
/// tree. (#54, audit b-9)
private final class PreparedSigningCache: @unchecked Sendable {
    static let shared = PreparedSigningCache()
    private let lock = NSLock()
    private var entry: Entry?
    private struct Entry {
        let key: String
        let sourceSHA256: String
        let storedAt: Date
        let stage: URL
        let root: URL
        let app: URL
        let info: [String: Any]
    }
    private func key(ipa: URL, identity: String) -> String { ipa.path + "|" + identity }
    func store(ipa: URL, identity: String, sourceSHA256: String, stage: URL, root: URL, app: URL, info: [String: Any]) {
        lock.lock()
        let old = entry
        entry = Entry(key: key(ipa: ipa, identity: identity), sourceSHA256: sourceSHA256, storedAt: Date(), stage: stage, root: root, app: app, info: info)
        lock.unlock()
        // Replaced entries are definitively dead. Never do native or disk I/O
        // under the cache lock or on the UI caller.
        if let old, old.stage != stage {
            MirsaManagedTmp.endDeferred(old.stage, archiveReuseRoot: old.root)
        }
    }
    func take(ipa: URL, identity: String) -> (stage: URL, root: URL, app: URL, info: [String: Any], sourceSHA256: String)? {
        lock.lock()
        guard let e = entry, e.key == key(ipa: ipa, identity: identity) else { lock.unlock(); return nil }
        entry = nil
        lock.unlock()
        if Date().timeIntervalSince(e.storedAt) >= 600 {
            MirsaManagedTmp.endDeferred(e.stage, archiveReuseRoot: e.root)
            return nil
        }
        // Consent retry transfers BOTH the live tree and native provenance.
        return (e.stage, e.root, e.app, e.info, e.sourceSHA256)
    }
    func discardAll() {
        lock.lock()
        let old = entry
        entry = nil
        lock.unlock()
        if let old { MirsaManagedTmp.endDeferred(old.stage, archiveReuseRoot: old.root) }
    }
}

enum PersonalCertificateSigner {
    struct Result {
        let url: URL
        let bundleIdentifierChanged: Bool
        let verification: PersonalProfileVerification
        // Snapshot from the exact signed staging bundle, before it is packed/deleted.
        // OTA must never unpack the output merely to recover these small fields.
        var signedInfoPlist: Data? = nil
        var installed = false
        var installError: String? = nil
    }
    /// Patch #76 (S-6) — free-space guard before signing. A signing needs the
    /// extracted tree (roughly 5x the IPA for a heavily compressed app like
    /// TikTok), the packed output, a verify extraction and a 2GB margin;
    /// without the check the failure came mid-operation as a cryptic ENOSPC.
    /// The estimate is deliberately conservative — better to refuse up front
    /// than to fail halfway through a multi-minute signing.
    static func ensureSigningRoom(for ipa: URL, at dir: URL = FileManager.default.temporaryDirectory) throws {
        let size = (try? ipa.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard size > 0 else { return }
        let extractedEstimate = size * 5
        let required = extractedEstimate * 3 + size + 2 * 1024 * 1024 * 1024
        let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? Int64.max
        if free < required {
            throw SideloadError.message(tr5(
                "Not enough free storage to sign this IPA (need about \(required / 1024 / 1024) MB, have \(max(free, 0) / 1024 / 1024) MB free).",
                "ما في مساحة كافية لتوقيع هالـ IPA (لازم تقريبًا \(required / 1024 / 1024) ميغا، والفاضي \(max(free, 0) / 1024 / 1024) ميغا).", de: "Nicht genügend freier Speicherplatz zum Signieren dieser IPA vorhanden (benötigt ca. \(required / 1024 / 1024) MB, verfügbar sind \(max(free, 0) / 1024 / 1024) MB).", ckb: "کۆگای بەتاڵ بەشی واژووکردنی ئەم IPAـیە ناکات (نزیکەی \(required / 1024 / 1024) مێگابایت پێویستە، \(max(free, 0) / 1024 / 1024) مێگابایتی بەتاڵ هەیە).", kmr: "Cihê vala têrê nake ku ev IPA were îmzekirin (nêzîkî \(required / 1024 / 1024) MB hewce ye, \(max(free, 0) / 1024 / 1024) MB vala heye)."))
        }
    }
    /// Extract and apply every non-signing edit. Shared by signed and configuration-only export.
    static func prepare(ipa: URL, stage: URL, options: PersonalProjectOptions, applyBundleID: Bool = true,
                        arabicTranslator: ArabicTranslating? = nil,
                        runtimeTranslator: RuntimeDictionaryTranslating = RuntimeArabicBackendTranslator(),
                        translationProgress: RuntimeTranslationProgressSink? = nil,
                        sourceComponentHashes: [String: String]? = nil,
                        reuseCompressedEntries: Bool = false) throws -> (root: URL, app: URL, info: [String: Any], originalSHA: String) {
        // Patch #76 (S-6): refuse up front when the disk cannot hold the
        // signing (extract + inject + pack + verify), instead of failing
        // mid-operation with a cryptic ENOSPC.
        RuntimeOriginalIPA.diagnosticEnvironment(ipa, stage: stage, label: "prepare")
        try RuntimeOriginalIPA.diagnosticSpan("prepare-free-space-guard") { try ensureSigningRoom(for: ipa, at: stage) }
        let fm = FileManager.default
        let prepareStarted = ProcessInfo.processInfo.systemUptime
        let originalSHA = try RuntimeOriginalIPA.diagnosticSpan("prepare-source-pin") { try RuntimeOriginalIPA.pin(ipa) }
        let sourceComponents = try sourceComponentHashes ?? PersonalInjectionProof.componentHashes(options)
        let extractStarted = ProcessInfo.processInfo.systemUptime
        RuntimeOriginalIPA.diagnosticLine("[mirsa-time] prepare-pin \(String(format: "%.3f", extractStarted - prepareStarted))s")
        let root = stage.appendingPathComponent("archive", isDirectory: true)
        try IPAEditorService.run("extract", input: ipa, output: root, reuseCompressedEntries: reuseCompressedEntries,
                                 sourcePin: originalSHA,
                                 snapshotRoot: reuseCompressedEntries ? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                                    .appendingPathComponent("MirsaSigningSnapshots62", isDirectory: true) : nil)
        RuntimeOriginalIPA.diagnosticLine("[mirsa-time] prepare-extract \(String(format: "%.3f", ProcessInfo.processInfo.systemUptime - extractStarted))s")
        let app = try RuntimeOriginalIPA.diagnosticSpan("prepare-enumerate-app") { try IPAEditorService.app(in: root) }
        ArabicLocalizationPipeline.lastNotice = nil
        // An explicit static translator selects the legacy localization path.
        // Production callers omit it and use the runtime translator exclusively.
        let runtimeAllowed = options.translateToArabic && arabicTranslator == nil
        if options.translateToArabic, let arabicTranslator {
            ArabicLocalizationPipeline.lastNotice = ArabicLocalizationPipeline.applyBlocking(app: app, translator: arabicTranslator)
        }
        if let overlay = options.bundleOverlay, !overlay.isEmpty, let blobs = options.bundleBlobs, let original = options.bundleOriginal {
            try BundleStagingApplier.apply(overlay, blobs: blobs, original: original, to: app)
        }
        try SigningSoundStore.apply(options.soundReplacements, to: app)
        if !options.existingLibraryEdits.isEmpty {
            try IPAEditorService.applyExistingLibraryEdits(options.existingLibraryEdits, to: app)
        }
        let originalInfo = try IPAEditorService.info(in: app)
        var info = originalInfo
        if let name = options.displayName {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 100 else {
                throw SideloadError.message("اكتب اسم تطبيق صالح.")
            }
            info["CFBundleDisplayName"] = name; info["CFBundleName"] = name
        }
        if applyBundleID, let id = options.bundleID {
            guard IPAEditorService.validBundleID(id) else { throw SideloadError.message("معرّف التطبيق غير صالح.") }
            info["CFBundleIdentifier"] = id
        }
        if let version = options.version {
            guard !version.isEmpty, version.count <= 64 else { throw SideloadError.message("رقم الإصدار غير صالح.") }
            info["CFBundleShortVersionString"] = version
        }
        switch options.gameMode {
        case .keep: break
        case .on: info["GCSupportsGameMode"] = true
        case .off: info["GCSupportsGameMode"] = false
        }
        if options.fileSharing { info["UIFileSharingEnabled"] = true; info["LSSupportsOpeningDocumentsInPlace"] = true }
        if options.removeURLSchemes { info.removeValue(forKey: "CFBundleURLTypes") }
        if let minimum = options.minimumOS, !minimum.isEmpty {
            guard minimum.range(of: #"^[0-9]{1,2}(\.[0-9]{1,2}){0,2}$"#, options: .regularExpression) != nil else {
                throw SideloadError.message("اكتب إصدار iOS صالح، مثل 15.0.")
            }
            info["MinimumOSVersion"] = minimum
        }
        if options.removeDeviceRestrictions {
            DeviceRestrictions.strip(&info)
            try DeviceRestrictions.stripExtensions(in: app)
        }
        if options.removeWatchApp {
            let watch = app.appendingPathComponent("Watch", isDirectory: true)
            if fm.fileExists(atPath: watch.path) { try fm.removeItem(at: watch) }
        }
        if options.removeEmbeddedProfile {
            let embedded = app.appendingPathComponent("embedded.mobileprovision")
            if fm.fileExists(atPath: embedded.path) { try fm.removeItem(at: embedded) }
        }
        if let png = options.iconPNG { try IPAEditorService.installIcon(png: png, in: app, info: &info) }
        if options.fixDarkIcon { _ = try PersonalDarkIconFixer.repair(app: app, info: info) }
        if options.fixWhiteIcon { try PersonalIconFixer.flattenAlpha(app: app, info: info) }
        try SigningAddons.apply(app: app, info: &info, options: options)
        try LiveEditSigning.$activeOptions.withValue(options) { try LiveEditSigning.apply(app: app, info: &info, enabled: options.liveEdit) }
        try BackgroundNotifications.apply(app: app, info: &info, options: options)
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"), options: .atomic)
        if options.displayName != nil {
            for language in try fm.contentsOfDirectory(at: app, includingPropertiesForKeys: nil) where language.pathExtension == "lproj" {
                let strings = language.appendingPathComponent("InfoPlist.strings")
                guard let size = try? strings.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4 * 1024 * 1024,
                      let data = try? Data(contentsOf: strings),
                      var localized = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { continue }
                localized.removeValue(forKey: "CFBundleDisplayName"); localized.removeValue(forKey: "CFBundleName")
                try PropertyListSerialization.data(fromPropertyList: localized, format: .binary, options: 0).write(to: strings, options: .atomic)
            }
        }
        if !options.injections.isEmpty {
            // Patch #76 (S-6): in-place injection on the extracted stage — no
            // plan copy, no backup. The stage is a disposable copy of the IPA
            // (thrown away on failure), so the transactional copy is pure waste
            // here (4-6GB per signing with tweaks).
            try IPAEditorService.run("inject_plan_in_place", input: app, newFirst: options.newTweaksFirst, injections: options.injections, order: options.injectionOrder, useLoader: options.useLoader, replaceCollisions: options.shouldReplaceCollisions)
        } else if !options.libraries.isEmpty {
            try IPAEditorService.run(options.useLoader ? "inject_loader" : "inject", input: app, executable: info["CFBundleExecutable"] as? String, libraries: options.libraries, newFirst: options.newTweaksFirst, replaceCollisions: options.shouldReplaceCollisions)
        }
        if runtimeAllowed {
            do {
            // Single scan per signing (patch #7): the scan runs once here,
            // AFTER every modification above (bundle ID, name, injections,
            // icon, overlays), and its result is reused by applyRequired
            // below — the counter climbs once from 0 to the full text count
            // instead of restarting, and the dictionary is built from the
            // final app's texts. The scan itself reports live progress
            // (per binary / per 1000 texts, throttled in the scanner).
            let scan: RuntimeTranslationScanner.Scan
            do {
                scan = try RuntimeTranslationScanner.scan(app: app, progress: { found, fraction in
                    translationProgress?.report(RuntimeTranslationProgress(phase: .scanning, textsFound: found,
                                                                           translated: 0, refreshPages: 0, scanFraction: fraction))
                })
            }
            catch { throw RuntimeArabicPipeline.failure(RuntimeTranslationStageError.at(error, .scan)) }
            do {
                ArabicLocalizationPipeline.lastNotice = try RuntimeArabicPipeline.applyRequired(app: app, translator: runtimeTranslator,
                    originalRevision: originalSHA, bundleIDOverride: options.bundleID, progress: translationProgress, scan: scan)
            } catch {
                // applyRequired commits transactionally. Server failure leaves the original strings intact.
                // The authenticated translator persists every scanned item before requesting a grant.
                ArabicLocalizationPipeline.lastNotice = RuntimeTranslationRetry.notice
            }
            } catch {
                ArabicLocalizationPipeline.lastNotice = RuntimeTranslationRetry.notice
            }
        }
        guard try PersonalInjectionProof.componentHashes(options) == sourceComponents else { throw PersonalInjectionProof.failure }
        // Patch #73 (S-4): the throwaway capture() is gone — sign() (and
        // exportConfigurationOnly()) capture the same state right after
        // prepare(), and nothing changes the tweaks in between.
        // Patch #74 (S-5): the IPA is hashed ONCE per signing (pin() above).
        // The re-hash here and in sign() is gone — the hash is passed through
        // prepare -> sign -> record instead of re-reading a ~1GB file.
        return (root, app, info, originalSHA)
    }
    /// Configuration-only export: same edits, NO signing. Caller must label the result unsigned.
    static func exportConfigurationOnly(ipa: URL, options: PersonalProjectOptions) throws -> URL {
        let fm = FileManager.default
        let stage = try RuntimeOriginalIPA.diagnosticSpan("temp-create-personal-config-including-registry-lock") { try MirsaManagedTmp.begin("personal-config") }
        defer { MirsaManagedTmp.end(stage) }
        try RuntimeOriginalIPA.diagnosticSpan("temp-directory-file-protection") { try fm.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete]) }
        let hashes = try RuntimeOriginalIPA.diagnosticSpan("initial-component-hashes") { try PersonalInjectionProof.componentHashes(options) }
        let (root, app, info, originalSHA) = try prepare(ipa: ipa, stage: stage, options: options, sourceComponentHashes: hashes)
        guard let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty else {
            throw SideloadError.message(PersonalSigningFileError.localized("Personal signing failed.", language: AppLanguageStore.snapshot.rawValue))
        }
        try IPAEditorService.run("validate", input: app.appendingPathComponent(executable))
        let proof = try PersonalInjectionProof.capture(app: app, options: options)
        let output = try pack(root: root, options: options, suffix: "-unsigned")
        do {
            // Patch #74 (S-5): verifyPacked returns its stage now — this
            // caller needs nothing from it, so delete it right away.
            if let packedStage = try PersonalInjectionProof.verifyPacked(output, app: app, snapshot: proof) {
                MirsaManagedTmp.end(packedStage)
            }
            try SigningAddons.verifyPacked(output, options: options)
            if options.liveEdit { try LiveEditSigning.$activeOptions.withValue(options) { try LiveEditSigning.verifyPacked(output) } }
            try PersonalInjectionProof.record(output, source: ipa, options: options, hashes: hashes, snapshot: proof, sourceSHA256: originalSHA)
        }
        catch { MirsaManagedTmp.end(output.deletingLastPathComponent()); throw error }
        return output
    }
    private static func pack(root: URL, options: PersonalProjectOptions, suffix: String = "", reuseCompressedEntries: Bool = false) throws -> URL {
        let fm = FileManager.default
        // Patch #66 — the output name comes from the global filename
        // template ([name] [displayName] [bundleId] [version] [timestamp]
        // {yyyyMMdd} {HHmm}); the per-project name is the fallback when
        // the template is empty. Values prefer the draft's options and
        // fall back to the app's own Info.plist.
        var filename: String
        do {
            let app = try IPAEditorService.app(in: root)
            let info = try IPAEditorService.info(in: app)
            let name = (options.displayName?.isEmpty == false ? options.displayName! : nil)
                ?? (info["CFBundleDisplayName"] as? String)
                ?? (info["CFBundleName"] as? String) ?? ""
            let bundleID = (options.bundleID?.isEmpty == false ? options.bundleID : nil)
                ?? (info["CFBundleIdentifier"] as? String) ?? ""
            let version = (options.version?.isEmpty == false ? options.version : nil)
                ?? (info["CFBundleShortVersionString"] as? String) ?? ""
            filename = MirsaSigningSettings.expandFilename(template: MirsaSigningSettings.filenameTemplate,
                                                          name: name, displayName: name, bundleID: bundleID, version: version)
        } catch {
            filename = options.outputFilename.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for known in [".ipa", ".tipa"] where filename.lowercased().hasSuffix(known) { filename = String(filename.dropLast(known.count)) }
        guard !filename.isEmpty, filename.count <= 120, !filename.contains("/"), !filename.contains("\\"),
              !filename.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              filename != ".", filename != ".." else { throw SideloadError.message("اسم ملف التصدير غير صالح.") }
        let exports = try RuntimeOriginalIPA.diagnosticSpan("temp-create-signed-export-including-registry-lock") { try MirsaManagedTmp.begin("signed-export") }
        var exported = false
        defer { if !exported { MirsaManagedTmp.end(exports) } }
        try RuntimeOriginalIPA.diagnosticSpan("temp-directory-file-protection") { try fm.createDirectory(at: exports, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete]) }
        let ext = options.exportExtension == "tipa" ? "tipa" : "ipa"
        let output = exports.appendingPathComponent(filename + suffix + "." + ext)
        do { try IPAEditorService.run("pack", input: root, output: output, reuseCompressedEntries: reuseCompressedEntries) }
        catch { throw error }
        exported = true
        return output
    }
    private static func customEntitlementsPath(_ options: PersonalProjectOptions, stage: URL) throws -> String {
        guard let data = options.customEntitlements else { return "" }
        guard data.count <= 64 * 1024,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil), plist is [String: Any] else {
            throw SideloadError.message("ملف Entitlements غير صالح.")
        }
        let url = stage.appendingPathComponent("custom.entitlements")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url.path
    }
    static func sign(ipa: URL, material: PersonalIdentityVault.Material, pairingPath: String, options: PersonalProjectOptions = .init(), cachedUDID: String? = nil, install: Bool = false,
                     installIntent: PersonalSigningInstallIntent43 = .signOnly,
                     control: PersonalSigningControl = PersonalSigningControl(), allowEncryptedSigning: Bool = false,
                     cleanupBatch: MirsaManagedTmp.CleanupBatch? = nil,
                     progress: @escaping (PersonalSigningEvent) -> Void = { _ in }) throws -> Result {
        let previousDiagnostics = RuntimeOriginalIPA.installDiagnosticSink { line in
            progress(PersonalSigningEvent(stage: .preparing, diagnosticLine: line))
        }
        defer { RuntimeOriginalIPA.restoreDiagnosticSink(previousDiagnostics) }
        // Patch #66 — per-phase timing for the signing log ([mirsa-time]).
        let signStarted = ProcessInfo.processInfo.systemUptime
        var phaseStarted = signStarted
        func logPhase(_ name: String) {
            let now = ProcessInfo.processInfo.systemUptime
            RuntimeOriginalIPA.diagnosticLine("[mirsa-time] \(name) \(String(format: "%.3f", now - phaseStarted))s (total \(String(format: "%.3f", now - signStarted))s)")
            phaseStarted = now
        }
        try control.checkpoint()
        progress(PersonalSigningEvent(stage: .preparing))
        let fm = FileManager.default
        let hashes = try RuntimeOriginalIPA.diagnosticSpan("initial-component-hashes") { try PersonalInjectionProof.componentHashes(options) }
        // #54: reuse the stage prepared for the encryption-consent retry
        // instead of extracting + translating + injecting a second time.
        let preparationIdentity = try PersonalInjectionProof.preparationIdentity(options, hashes: hashes)
        let cached = PreparedSigningCache.shared.take(ipa: ipa, identity: preparationIdentity)
        let stage: URL
        var keepStage = false
        if let cached {
            stage = cached.stage
        } else {
            stage = try RuntimeOriginalIPA.diagnosticSpan("temp-create-sign-including-registry-lock") { try MirsaManagedTmp.begin("sign") }
            try RuntimeOriginalIPA.diagnosticSpan("temp-directory-file-protection") {
                try fm.createDirectory(at: stage, withIntermediateDirectories: true,
                                       attributes: [.protectionKey: FileProtectionType.complete])
            }
        }
        defer {
            if !keepStage {
                let archiveRoot = stage.appendingPathComponent("archive", isDirectory: true)
                if let cleanupBatch { cleanupBatch.append(stage, archiveReuseRoot: archiveRoot) }
                else { MirsaManagedTmp.endDeferred(stage, archiveReuseRoot: archiveRoot) }
            }
        }
        let root: URL
        let app: URL
        let info: [String: Any]
        // Patch #74 (S-5): the IPA hash is computed once per signing and
        // passed through — prepare() returns it on the fresh path; on the
        // cached (consent-retry) path prepare() is skipped, so pin() here.
        let originalSHA: String
        if let cached {
            (root, app, info) = (cached.root, cached.app, cached.info)
            originalSHA = try RuntimeOriginalIPA.pin(ipa)
            guard originalSHA == cached.sourceSHA256 else { throw PersonalInjectionProof.failure }
        } else {
            // Live Arabic translation progress during preparation: the sink
            // reports scan/refresh/Gemini counts, mapped to preparing-stage
            // events so the install log shows real numbers (texts found,
            // translated, still queued) instead of sitting on "Preparing".
            // The handler reaches the signing operation through the same
            // progress callback as the signer events (MainActor hop included).
            let translationSink = RuntimeTranslationProgressSink()
            translationSink.handler = { update in
                progress(PersonalSigningEvent(stage: .preparing, fraction: update.fraction,
                                              completed: UInt64(update.translated), total: UInt64(update.textsFound),
                                              translation: update))
            }
            (root, app, info, originalSHA) = try prepare(ipa: ipa, stage: stage, options: options, applyBundleID: false,
                                            translationProgress: translationSink, sourceComponentHashes: hashes, reuseCompressedEntries: true)
        }
        logPhase("prepare")
        let injectionProof = try RuntimeOriginalIPA.diagnosticSpan("pre-sign-capture-injection-proof") { try PersonalInjectionProof.capture(app: app, options: options) }
        let runtimeBundleID = options.bundleID ?? (info["CFBundleIdentifier"] as? String ?? "")
        let runtimeConfiguration = options.translateToArabic && FileManager.default.fileExists(atPath: app.appendingPathComponent("Frameworks/MirsaTranslations.json").path)
            ? try RuntimeOriginalIPA.diagnosticSpan("pre-sign-runtime-proof") { try RuntimeArabicPipeline.verifyInstalled(app: app, revision: originalSHA, bundleID: runtimeBundleID) } : nil
        let reportURL = stage.appendingPathComponent("encryption.json")
        try RuntimeOriginalIPA.diagnosticSpan("pre-sign-encryption-scan") { try IPAEditorService.run("signing_encryption", input: app, output: reportURL, signingOptions: options) }
        let encryption = try RuntimeOriginalIPA.diagnosticParse(stage: "read-signing-encryption-report", file: "encryption.json") {
            try JSONDecoder().decode(PersonalEncryptionWarning.self, from: Data(contentsOf: reportURL))
        }
        if encryption.requiresConsent && !allowEncryptedSigning {
            PreparedSigningCache.shared.store(ipa: ipa, identity: preparationIdentity, sourceSHA256: originalSHA, stage: stage, root: root, app: app, info: info)
            keepStage = true
            throw encryption
        }
        let profile = stage.appendingPathComponent("profile.mobileprovision")
        try RuntimeOriginalIPA.diagnosticSpan("pre-sign-profile-write") { try material.profile.write(to: profile, options: [.atomic, .completeFileProtection]) }
        let (key, certificate) = try RuntimeOriginalIPA.diagnosticSpan("pre-sign-p12-identity-import") { try PersonalIdentityVault.identity(material) }
        let request: [String: Any] = try RuntimeOriginalIPA.diagnosticSpan("pre-sign-build-request-and-extra-profiles") { installIntent.applying(to: ["operation": "personal_sign", "input": app.path,
                                      "profile": profile.path, "private_key": key.base64EncodedString(),
                                      "certificate": certificate.base64EncodedString(),
                                      "pairing_path": pairingPath,
                                      "cached_only": true,
                                      "cached_udid": cachedUDID ?? "",
                                      "bundle_id": options.bundleID ?? "",
                                      "allow_encrypted_signing": allowEncryptedSigning,
                                      "remove_extensions": options.removeExtensions,
                                      "remove_watch": options.removeWatchApp,
                                      "remove_app_clips": options.removeAppClips,
                                      "strict_profile": options.strictProfile,
                                     "omit_embedded_profile": options.removeEmbeddedProfile,
                                      "custom_entitlements_path": try customEntitlementsPath(options, stage: stage),
                                      "profiles": try options.additionalProfiles.enumerated().map { index, data in
                                          let url = stage.appendingPathComponent("profile-extra-\(index).mobileprovision")
                                          try data.write(to: url, options: [.atomic, .completeFileProtection])
                                          return url.path
                                      }]) }
        try control.checkpoint()
        // Crash-reason record (#26): if Mirsa is jetsammed mid-signing the
        // process dies without running any defer, so this file is the only
        // trace. Written before the heavy step; the defer below clears it on
        // every normal exit (success or handled error).
        let crashRecord = SigningCrashRecordStore.begin(
            operation: "personal_sign",
            appName: (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String ?? runtimeBundleID),
            bundleId: runtimeBundleID,
            step: "signing")
        defer { SigningCrashRecordStore.clear() }
        // #38: sample the footprint through the heavy steps, so a jetsam
        // leaves the memory that proves it — not just the step it died in.
        // This defer is registered after clear's, so it runs first and the
        // sampler can never resurrect the cleared record.
        let memorySampler = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { break }
                SigningCrashRecordStore.updateMemory(crashRecord)
            }
        }
        defer { memorySampler.cancel() }
        let callback = PersonalSigningCallback(control: control, report: progress)
        let context = Unmanaged.passRetained(callback).toOpaque()
        defer { Unmanaged<PersonalSigningCallback>.fromOpaque(context).release() }
        let bytes = try RuntimeOriginalIPA.diagnosticSpan("pre-sign-serialize-request") { try JSONSerialization.data(withJSONObject: request) }
        logPhase("pre-sign-proof-encryption-identity-request")
        // Report the actual FFI boundary, not the first completed-bundle tick.
        progress(PersonalSigningEvent(stage: .signing))
        guard let text = String(data: bytes, encoding: .utf8),
              let response = text.withCString({ request in
                  personalEditorRunProgress(request, { context, completed, total in
                      guard let context else { return 0 }
                      let box = Unmanaged<PersonalSigningCallback>.fromOpaque(context).takeUnretainedValue()
                      guard !box.control.isCancelled else { return 0 }
                      box.report(.signing(completed: completed, total: total))
                      return 1
                  }, context)
              }) else {
            throw SideloadError.message("Personal signer did not respond.")
        }
        defer { al_string_free(response) }
        let data = Data(String(cString: response).utf8)
        let result = try RuntimeOriginalIPA.diagnosticParse(stage: "parse-personal-sign-response", file: "<ffi-sign-response>", {
            try JSONSerialization.jsonObject(with: data)
        }) as? [String: Any]
        guard result?["ok"] as? Bool == true else {
            throw SideloadError.message(PersonalSigningFileError.localized(result?["error"] as? String ?? "Personal signing failed.", language: AppLanguageStore.snapshot.rawValue))
        }
        logPhase("sign")
        if options.liveEdit { try LiveEditSigning.$activeOptions.withValue(options) { try LiveEditSigning.verify(app: app) } }
        // Export contains the signed app and, unless omitted, its public profile,
        // never P12, password or private key.
        try control.checkpoint()
        // Final post-sign checks below run against the actual packed bytes.
        // Do not repeat them on the workspace immediately before packaging.
        progress(PersonalSigningEvent(stage: .packaging))
        SigningCrashRecordStore.update(crashRecord, step: "packaging")
        logPhase("post-sign-proof")
        RuntimeOriginalIPA.diagnosticEnvironment(ipa, stage: stage, label: "before-archive")
        // Fresh prepare and consent-cache retries both preserve this exact root.
        // Rust falls back safely if its bounded same-process snapshot was evicted.
        let output = try pack(root: root, options: options, reuseCompressedEntries: true)
        RuntimeOriginalIPA.diagnosticEnvironment(output, stage: stage, label: "after-archive")
        logPhase("pack")
        var handedOff = false
        defer { if !handedOff { if let cleanupBatch { cleanupBatch.append(output.deletingLastPathComponent()) } else { MirsaManagedTmp.endDeferred(output.deletingLastPathComponent()) } } }
        // One post-sign verification stage for the actual exported archive.
        // Full consumers share one tree; selective-only proofs stay bounded.
        let needsFullPackedProof = options.translateToArabic || options.backgroundNotifications ||
            SigningAddons.needsPackedProof(options)
        if needsFullPackedProof {
            let finalStage = try MirsaManagedTmp.begin("shared-final-packed-proof")
            defer {
                if let cleanupBatch { cleanupBatch.append(finalStage) }
                else { MirsaManagedTmp.endDeferred(finalStage) }
            }
            let unpacked = finalStage.appendingPathComponent("archive")
            try IPAEditorService.run("extract", input: output, output: unpacked)
            let finalApp = try IPAEditorService.app(in: unpacked)
            try PersonalInjectionProof.verifyPackedApp(finalApp, app: app, snapshot: injectionProof)
            if runtimeConfiguration != nil {
                let actual = try IPAEditorService.info(in: finalApp)["CFBundleIdentifier"] as? String
                guard actual == runtimeBundleID else { throw RuntimeTranslationError.invalid }
                try RuntimeArabicPipeline.verifyInstalled(app: finalApp, revision: originalSHA, bundleID: runtimeBundleID,
                                                         expectedConfiguration: runtimeConfiguration)
            }
            if options.backgroundNotifications {
                try BackgroundNotifications.verifyInstalled(app: finalApp, methods: options.backgroundMethods)
            }
            try SigningAddons.verify(app: finalApp, options: options)
        } else {
            _ = try RuntimeOriginalIPA.diagnosticSpan("packed-injection-proof-including-extraction") {
                try PersonalInjectionProof.verifyPacked(output, app: app, snapshot: injectionProof)
            }
        }
        // Keep the authorized inspector's existing independent packed verification.
        if options.liveEdit { try LiveEditSigning.$activeOptions.withValue(options) { try LiveEditSigning.verifyPacked(output) } }
        try RuntimeOriginalIPA.diagnosticSpan("output-hash-and-proof-record") { try PersonalInjectionProof.record(output, source: ipa, options: options, hashes: hashes, snapshot: injectionProof, sourceSHA256: originalSHA) }
        let signedInfo = try RuntimeOriginalIPA.diagnosticSpan("post-sign-read-final-info") { try IPAEditorService.info(in: app) }
        var r = Result(url: output, bundleIdentifierChanged:
            (signedInfo["CFBundleIdentifier"] as? String) != (info["CFBundleIdentifier"] as? String),
            verification: PersonalProfileVerification.parse(result ?? [:]))
        r.signedInfoPlist = try RuntimeOriginalIPA.diagnosticSpan("post-sign-snapshot-final-info") { try PropertyListSerialization.data(fromPropertyList: signedInfo, format: .binary, options: 0) }
        logPhase("verify")
        let inputBytes = (try? fm.attributesOfItem(atPath: ipa.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let outputBytes = (try? fm.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.uint64Value ?? 0
        RuntimeOriginalIPA.diagnosticLine("[mirsa-time] archive-bytes input=\(inputBytes) output=\(outputBytes)")
        if install {
            // Real device install of the just-signed bundle. The packed IPA is kept on failure.
            SigningCrashRecordStore.update(crashRecord, step: "installing")
            do {
                try control.checkpoint()
                progress(PersonalSigningEvent(stage: .connecting))
                _ = try SideloadService.installSigned(appPath: app.path) { fraction, stage in
                    // Callback 100 can precede the backend's final success/error response.
                    if let event = PersonalSigningEvent.installation(fraction, stage: stage) { progress(event) }
                }
                r.installed = true
            }
            catch { r.installError = error.localizedDescription }
        }
        handedOff = true
        return r
    }
}

/// Patch #69 — a certificate file (P12 / mobileprovision) shared to Mirsa.
/// ContentView's onOpenURL snapshots the file here; PersonalCertificateView
/// consumes it when the import form appears. The notification opens the
/// certificate sheet (PersonalAppsHub) and the add form (manager view).
enum MirsaIncomingCertificate {
    @MainActor static var pending: URL?
}

extension Notification.Name {
    static let mirsaIncomingCertificate = Notification.Name("mirsaIncomingCertificate")
}

struct PersonalCertificateView: View {
    var onSaved: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var p12: Data?
    @State private var profile: Data?
    @State private var password = ""
    @State private var showPassword = false
    @State private var p12Name = ""
    @State private var profileName = ""
    @State private var picker: ImportKind?
    @State private var message: String?
    @State private var saving = false
    @State private var latest: PersonalIdentityVault.SavedIdentity?
    @State private var count = 0
    @State private var allIdentities: [PersonalIdentityVault.SavedIdentity] = []
    @State private var defaultID: String?
    @State private var phase = 0.0
    @State private var showQueue = false
    @FocusState private var passwordFocused: Bool
    private enum ImportKind: String, Identifiable { case p12, profile; var id: String { rawValue } }

    private var canSave: Bool { p12 != nil && profile != nil && !saving }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(personalText("Sign apps with a certificate", "توقيع التطبيقات بشهادة"), systemImage: "signature")
                .font(.title3.bold())
            Text(personalText("Use your own P12 and provisioning profile. Apple ID and Container signing stay unchanged. Everything is signed locally.",
                              "استخدم شهادة P12 وملف mobileprovision تبعك. حساب Apple ID والحاوية بيضلوا متل ما هنن. التوقيع بيصير على جهازك."))
                .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
            fileCard(kind: .p12, icon: "person.badge.key.fill", title: personalText("Import P12", "استيراد P12"), name: p12Name, done: p12 != nil)
            passwordField
            fileCard(kind: .profile, icon: "doc.badge.gearshape.fill", title: personalText("Import mobileprovision", "استيراد mobileprovision"), name: profileName, done: profile != nil)
            Button { save() } label: {
                HStack(spacing: 8) {
                    if saving { ProgressView() } else { Image(systemName: "lock.shield.fill") }
                    Text(personalText("Save certificate securely", "حفظ الشهادة بأمان")).fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .foregroundStyle(.white)
                .background(LinearGradient(colors: [Color.green, Color.teal], startPoint: .leading, endPoint: .trailing)
                    .opacity(canSave ? 1 : 0.3), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }.buttonStyle(.mirsaPress).disabled(!canSave)
            if let latest { savedCard(latest) }
            if count >= 1 {
                VStack(alignment: .leading, spacing: 8) {
                    Text(personalText("Default certificate", "الشهادة الافتراضية"))
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Menu {
                        Picker(personalText("Default certificate", "الشهادة الافتراضية"), selection: $defaultID) {
                            ForEach(allIdentities) { item in
                                Text(item.name).tag(Optional(item.id))
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(allIdentities.first(where: { $0.id == defaultID })?.name ?? latest?.name ?? "")
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .layoutPriority(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(personalText("Default certificate", "الشهادة الافتراضية"))
                    .accessibilityValue(allIdentities.first(where: { $0.id == defaultID })?.name ?? latest?.name ?? "")
                    .accessibilityIdentifier("default-certificate-picker")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .onChange(of: defaultID) { _, id in
                    guard let id else { return }
                    do {
                        try PersonalIdentityVault.select(id)
                        reloadSaved()
                    } catch { message = error.localizedDescription }
                }
                Text(personalText("Install with certificate uses this certificate directly, without asking. With a single certificate it is the default automatically.", "التثبيت عبر الشهادة بيستخدم هالشهادة فوراً بلا ما يسأل. ولما تكون شهادة وحدة بس، هي الافتراضية تلقائياً."))
                    .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("default-certificate-note")
            }
            Button { showQueue = true } label: {
                Label(sgText("Signing queue and app clone", "طابور التوقيع ونسخ التطبيقات", "ڕیزی واژووکردن و کلۆنی ئەپ", "Rêzika îmzekirinê û klona sepanê"), systemImage: "square.stack.3d.up.fill")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
            }.buttonStyle(.mirsaSecondary).accessibilityIdentifier("open-signing-queue")
            Text(PersonalEncryptionWarning.localized(AppLanguageStore.snapshot, [
                "Encrypted code shows a warning before signing; signing does not decrypt it. The certificate and profile must be valid. iOS decides whether installation and launch are allowed.",
                "الكود المشفّر بيظهر تحذير قبل التوقيع؛ التوقيع ما بيفك التشفير. لازم الشهادة والبروفايل يكونوا صالحين. iOS بيقرر قبول التثبيت وفتح التطبيق.",
                "کۆدی ڕەمزکراو پێش واژۆکردن ئاگاداری پیشان دەدات؛ واژۆکردن ڕەمز ناکاتەوە. بڕوانامە و پرۆفایل دەبێت دروست بن. iOS بڕیار دەدات لەسەر دامەزراندن و کردنەوە.",
                "Koda şîfrekirî berî îmzekirinê hişyarî nîşan dide; îmzekirin şîfreyê venake. Sertîfîka û profîl divê derbasdar bin. iOS li ser sazkirin û vekirinê biryar dide."
            ]))
                .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("personal-certificate-signing-note")
            if let message { Text(message).font(.footnote).textSelection(.enabled) }
        }
        .padding(18).appsGlass(cornerRadius: 28)
        .environment(\.layoutDirection, .leftToRight)
        .disabled(saving)
        .sheet(isPresented: $showQueue) { SigningQueueView() }
        .sheet(item: $picker) { kind in
            DocumentPickerView(allowedContentTypes: [UTType(filenameExtension: kind == .profile ? "mobileprovision" : kind.rawValue) ?? .data]) { url in
                receive(url, kind: kind)
            }
        }
        .task {
            reloadSaved()
            // Patch #69 — a P12 / mobileprovision shared to Mirsa lands here
            // pre-filled, so the user only adds the missing half + password.
            if let url = MirsaIncomingCertificate.pending {
                MirsaIncomingCertificate.pending = nil
                let kind: ImportKind = url.pathExtension.lowercased() == "mobileprovision" ? .profile : .p12
                receive(url, kind: kind)
            }
            if !reduceMotion && scenePhase == .active {
                withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { phase = 360 }
            }
        }
        .onChange(of: scenePhase) { _, active in
            if active == .active && !reduceMotion {
                withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { phase = 360 }
            } else {
                phase = 0
            }
        }
        .onDisappear { password = ""; p12 = nil; profile = nil; p12Name = ""; profileName = "" }
    }

    private func border(_ active: Bool) -> some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(active
                ? AnyShapeStyle(AngularGradient(colors: [.green, .teal, .purple, .green], center: .center, angle: .degrees(phase)))
                : AnyShapeStyle(Color.white.opacity(0.14)), lineWidth: active ? 1.8 : 1)
    }
    private func fileCard(kind: ImportKind, icon: String, title: String, name: String, done: Bool) -> some View {
        Button { picker = kind } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title2).foregroundStyle(done ? Color.green : Color.blue).frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(done ? name : personalText("Tap to choose a file", "اضغط لاختيار ملف")).font(.caption)
                        .foregroundStyle(MirsaPalette.textSecondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Image(systemName: done ? "checkmark.circle.fill" : "plus.circle").foregroundStyle(done ? Color.green : Color.secondary)
            }
            .padding(14).background(MirsaPalette.textPrimary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(border(done))
        }.buttonStyle(.mirsaPress)
    }
    private var passwordField: some View {
        HStack(spacing: 10) {
            Image(systemName: "key.fill").foregroundStyle(MirsaPalette.textSecondary)
            Group {
                if showPassword {
                    TextField("", text: $password, prompt: Text(personalText("P12 password", "كلمة سر P12")).foregroundStyle(MirsaPalette.textSecondary))
                } else {
                    SecureField("", text: $password, prompt: Text(personalText("P12 password", "كلمة سر P12")).foregroundStyle(MirsaPalette.textSecondary))
                }
            }
            .focused($passwordFocused).textContentType(.password)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            Button { showPassword.toggle() } label: {
                Image(systemName: showPassword ? "eye.slash.fill" : "eye.fill").foregroundStyle(MirsaPalette.textSecondary)
            }.buttonStyle(.mirsaPress)
        }
        .padding(14).background(MirsaPalette.textPrimary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(border(passwordFocused))
    }
    private func savedCard(_ item: PersonalIdentityVault.SavedIdentity) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(personalText("Selected certificate", "الشهادة المحددة") + (count > 1 ? " (\(count))" : ""), systemImage: "lock.shield.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(item.verification.isVerified ? Color.green : Color.orange)
            Text(item.name).font(.headline).lineLimit(2)
            Text(tr5("Device match is not checked yet. It is checked when signing, through the device connection.", "تطابق الجهاز لسا مو مفحوص. بينفحص وقت التوقيع عبر الاتصال بالجهاز.", de: "Die Geräteübereinstimmung ist noch nicht geprüft. Sie wird beim Signieren über die Geräteverbindung geprüft.", ckb: "گونجانی ئامێر هێشتا نەپشکنراوە. لە کاتی واژۆکردن لە ڕێگەی پەیوەندی ئامێرەوە دەپشکنرێت.", kmr: "Lihevhatina cîhazê hê nehatiye kontrolkirin. Dema îmzekirinê bi girêdana cîhazê tê kontrolkirin.")).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
            if !item.verification.isVerified {
                Label(item.verification.warningText, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text(tr("Team ID: ", "معرّف الفريق: ") + "\u{2066}\(item.teamID)\u{2069}").font(.caption).foregroundStyle(MirsaPalette.textSecondary)
            Text(MirsaBidi.isolateLTR(item.bundleID)).font(.caption2).foregroundStyle(MirsaPalette.textSecondary).lineLimit(1).truncationMode(.middle).mirsaLTRIdentifier()
            if !item.profileType.isEmpty { Text(item.profileType).font(.caption2).foregroundStyle(MirsaPalette.textSecondary) }
            if let e = item.expiry {
                Text(personalText("Local expiry date: ", "تاريخ الانتهاء المحلي: ") + e.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2).foregroundStyle(MirsaPalette.textSecondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background((item.verification.isVerified ? Color.green : Color.orange).opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
    private func reloadSaved() {
        Task {
            do {
                let (all, id) = try await PersonalIdentityVault.offMain {
                    (try PersonalIdentityVault.savedIdentities(), try PersonalIdentityVault.selectedID())
                }
                count = all.count
                allIdentities = all
                defaultID = id ?? all.first?.id
                latest = all.first { $0.id == id } ?? all.first
            } catch { message = error.localizedDescription }
        }
    }
    private func receive(_ url: URL, kind: ImportKind) {
        let access = url.startAccessingSecurityScopedResource()
        let limit = kind == .profile ? 256 * 1024 : 1024 * 1024
        let fileName = url.lastPathComponent
        let invalidMessage = personalText("File is empty, not a regular file, or too large.", "الملف فاضي أو مو عادي أو كبير كتير.")
        Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) { () throws -> Data in
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard size.isRegularFile == true, let bytes = size.fileSize, bytes > 0, bytes <= limit else {
                        throw SideloadError.message(invalidMessage)
                    }
                    return try Data(contentsOf: url)
                }.value
                message = nil
                switch kind {
                case .p12: p12 = data; p12Name = fileName; password = ""
                case .profile: profile = data; profileName = fileName
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }
    private func save() {
        guard let p12, let profile else { return }
        saving = true; message = nil
        let material = PersonalIdentityVault.Material(p12: p12, password: password, profile: profile)
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    _ = try PersonalIdentityVault.identity(material)
                    try PersonalIdentityVault.save(material)
                }.value
                self.p12 = nil; self.profile = nil; password = ""; p12Name = ""; profileName = ""
                reloadSaved()
                message = personalText("Saved. Profile compatibility is checked when signing.", "انحفظت. تطابق الملف بينفحص وقت التوقيع.")
                onSaved?()
            } catch { message = error.localizedDescription }
            saving = false
        }
    }
}
struct PersonalSignedShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
