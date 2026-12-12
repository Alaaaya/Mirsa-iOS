import Foundation
import CryptoKit
import CoreFoundation

enum RuntimeArabicText {
    static var encrypted: String { personalText("This app is encrypted, so it cannot be translated.", "هالتطبيق مشفّر، وما فينا نعرّبه.") }
    static var unavailable: String { personalText("Arabic translation is not activated. Activate the translation service, then sign again. Signing was stopped; the original app was kept.", "خدمة التعريب مو مفعّلة. فعّل خدمة التعريب وبعدين أعد التوقيع. وقف التوقيع، والملف الأصلي ما تغيّر.") }
    static var signIn: String { personalText("Your Mirsa session expired or is missing. Open Mirsa, sign in again, then retry signing. No file was exported.", "جلسة حسابك بمرسى منتهية أو مو موجودة. افتح مرسى وسجّل دخولك من جديد، وبعدين أعد التوقيع. ما تم تصدير أي ملف.") }
    static var failed: String { personalText("Could not add Arabic translation. Signing was stopped; check the connection and try again. The original app was kept.", "ما قدرت أضيف التعريب. وقف التوقيع؛ تأكد من الاتصال وجرّب مرة تانية. الملف الأصلي ما تغيّر.") }
    static var offline: String { personalText("Arabic dictionary added. Online translation is unavailable.", "انضاف قاموس التعريب. ترجمة النصوص الناقصة عبر الإنترنت مو متاحة.") }
    /// Gemini free-tier exhaustion (429/quota): signing continues, the texts are
    /// queued for review, and the Arabic arrives online after reopening.
    static var queued: String { personalText("Translation is coming in batches. Come back in a few minutes and you'll find the app Arabized; the rest completes on its own.", "الترجمة عم تنزل على دفعات. ارجع بعد كم دقيقة وبتلاقي التطبيق معرّب، والباقي بيكمل لحالو.") }
}

/// A complete, authenticated refresh for precisely one account capability/app revision.
/// Unlike scanner results this includes reviewed strings first discovered at runtime.
struct RuntimeCanonicalDictionary {
    let bundleID: String
    let revision: String
    let translations: [String: String]
}

struct RuntimeTranslationPackage {
    /// Exact source text to Arabic. Contains no user/provider credentials.
    let translations: [String: String]
    var online: [String: String]? = nil
    var queueReceipts: [[String: Any]] = []
    var deferredReasons: [String] = []
    var canonicalDictionary: RuntimeCanonicalDictionary? = nil
    /// Per-group dictionary failures, stable tokens only (http_503, network,
    /// timeout, ...). A signed IPA records WHY its dictionary is empty
    /// instead of failing silently.
    var dictionaryErrors: [String] = []
}

protocol RuntimeDictionaryTranslating {
    func dictionary(bundleID: String, revision: String, items: [ArabicIPALocalizer.Item]) async throws -> RuntimeTranslationPackage
    /// Progress-reporting variant. The backend translator overrides it with
    /// live scan/refresh/Gemini progress; translators that do not report
    /// progress keep the plain call through the default below.
    func dictionary(bundleID: String, revision: String, items: [ArabicIPALocalizer.Item],
                    progress: RuntimeTranslationProgressSink?) async throws -> RuntimeTranslationPackage
}

extension RuntimeDictionaryTranslating {
    func dictionary(bundleID: String, revision: String, items: [ArabicIPALocalizer.Item],
                    progress: RuntimeTranslationProgressSink?) async throws -> RuntimeTranslationPackage {
        try await dictionary(bundleID: bundleID, revision: revision, items: items)
    }
}

/// Live signing-time translation progress, shown in Arabic by the signing
/// log. `translated` counts embedded translations so far (stored canonical
/// + fast Gemini attempt); `pending` is the rest, still English on first
/// launch until it arrives OTA after install.
struct RuntimeTranslationProgress: Equatable {
    enum Phase: String { case scanning, refreshing, translating, done }
    var phase: Phase
    var textsFound: Int
    var translated: Int
    var pending: Int { max(0, textsFound - translated) }
    /// Refresh pages fetched so far (0 outside the refresh phase).
    var refreshPages: Int
    /// Scan progress 0...1 while phase == .scanning: during the scan
    /// translated is still 0, so fraction would sit at 0 for a minute
    /// without this. Outside .scanning it is ignored.
    var scanFraction: Double = 0
    /// Gemini groups finished / attempted this signing (0 outside the
    /// translating phase). The fast attempt is capped (patch #5: at most 8
    /// groups / 20s), so the group count is the honest translating measure.
    var geminiGroupsDone: Int = 0
    var geminiGroupsTotal: Int = 0
    /// Total dictionary entries the server reports for this bundle/revision
    /// (0 when it reports none). Refresh progress is scanned/total.
    var refreshTotal: Int = 0
    /// Why the fast Gemini attempt stopped early, when it did
    /// (provider_429, provider_503, provider_empty, ...). Shown on the
    /// final line so the user knows the rest arrives OTA, and why.
    var deferredReason: String? = nil
    /// Fraction of the translation job itself — work progress, NOT the
    /// share of texts already translated: scan 0→0.5, refresh 0.5→0.7,
    /// Gemini 0.7→1.0, done 1.0. The old translated/textsFound value
    /// pinned the signing bar at 10% for the whole preparation: the scan
    /// already pushed it to 1, and translated/textsFound stays near 0 for
    /// a fresh app (the rest arrives OTA), so the bar never moved again
    /// through refresh or Gemini. Each phase now advances the bar.
    var fraction: Double {
        switch phase {
        case .scanning: return min(1, max(0, scanFraction)) * 0.5
        case .refreshing:
            let p: Double
            if refreshTotal > 0 { p = min(1, Double(translated) / Double(refreshTotal)) }
            else if refreshPages > 0 { p = min(1, Double(refreshPages) / Double(refreshPages + 1)) }
            else { p = 0 }
            return 0.5 + 0.2 * p
        case .translating:
            let p = geminiGroupsTotal > 0 ? Double(geminiGroupsDone) / Double(geminiGroupsTotal) : 0
            return 0.7 + 0.3 * min(1, max(0, p))
        case .done: return 1
        }
    }
}

/// Thread-safe progress sink: the translator runs inside a detached task
/// while signing, so the handler is reached through this box, never a
/// closure captured across the task boundary.
final class RuntimeTranslationProgressSink: @unchecked Sendable {
    var handler: ((RuntimeTranslationProgress) -> Void)?
    func report(_ progress: RuntimeTranslationProgress) { handler?(progress) }
}

enum RuntimeTranslationError: Error { case notConfigured, network, invalid, timeout, changedOriginal, httpStatus(Int) }

/// Per-attempt state only. Codes contain no paths, labels, tokens or account identifiers.
enum RuntimeTranslationStage: String, CaseIterable {
    case preflight, scan, metadata, endpoint, auth, identity, issue, activation, dictionary
    case refresh, canonical, merge, copy, injection, config, verify, commit, wait

    var code: String { "RT27-" + rawValue.uppercased() }
    var notice: String {
        switch self {
        case .preflight, .scan:
            return personalText("Could not scan this app before contacting the translation service. The original app was kept.",
                                "ما قدرنا نفحص ملفات التطبيق قبل الاتصال بخدمة التعريب. الملف الأصلي ما تغيّر.")
        case .metadata:
            return personalText("The app identifier or revision is invalid. The original app was kept.",
                                "معرّف التطبيق أو بصمة نسخته مو صالحين. الملف الأصلي ما تغيّر.")
        case .endpoint:
            return personalText("The translation service address is invalid. The original app was kept.",
                                "عنوان خدمة التعريب مو صالح. الملف الأصلي ما تغيّر.")
        case .auth, .identity:
            return personalText("Could not prepare your account session before contacting translation. Check your connection and that you are signed in. The original app was kept.",
                                "ما قدرنا نجهّز جلسة حسابك قبل الاتصال بخدمة التعريب. تأكد من الاتصال وإنك مسجّل دخولك. الملف الأصلي ما تغيّر.")
        case .issue, .activation:
            return personalText("Could not activate translation for this signing attempt. The original app was kept.",
                                "ما قدرنا نفعّل التعريب لمحاولة التوقيع هاي. الملف الأصلي ما تغيّر.")
        case .dictionary:
            return personalText("Could not fetch the app translation batch. The original app was kept.",
                                "ما قدرنا نجيب دفعة ترجمة التطبيق. الملف الأصلي ما تغيّر.")
        case .refresh, .canonical:
            return personalText("Could not fetch or validate the complete translation dictionary. The original app was kept.",
                                "ما قدرنا نجيب قاموس التعريب الكامل أو نتحقّق منه. الملف الأصلي ما تغيّر.")
        case .merge:
            return personalText("Could not validate the dictionary for this exact app revision. The original app was kept.",
                                "ما قدرنا نطابق قاموس التعريب مع نسخة التطبيق. الملف الأصلي ما تغيّر.")
        case .copy, .injection, .config, .verify, .commit:
            return personalText("Could not embed or verify translation inside the app. The original app was kept.",
                                "ما قدرنا نركّب التعريب داخل التطبيق أو نتحقّق منه. الملف الأصلي ما تغيّر.")
        case .wait:
            return personalText("Translation preparation timed out. The original app was kept.",
                                "تجهيز التعريب أخد وقت زيادة وتوقّف. الملف الأصلي ما تغيّر.")
        }
    }
}

struct RuntimeTranslationStageError: Error {
    let stage: RuntimeTranslationStage
    let underlying: Error
    static func at(_ error: Error, _ stage: RuntimeTranslationStage) -> Error {
        error is RuntimeTranslationStageError ? error : RuntimeTranslationStageError(stage: stage, underlying: error)
    }
}


/// The retained library IPA is the immutable input, never a previous signed export.
/// Hash sidecars migrate/delete alongside that original and are checked before every preparation.
enum RuntimeOriginalIPA {
    // Attempt-scoped synchronous sink. Never intercept process stdout or another signing.
    private final class DiagnosticSink: NSObject {
        let emit: (String) -> Void
        init(_ emit: @escaping (String) -> Void) { self.emit = emit }
    }
    private static let diagnosticKey = "mirsa.signing.diagnostic-sink42"
    @discardableResult static func installDiagnosticSink(_ emit: @escaping (String) -> Void) -> Any? {
        let previous = Thread.current.threadDictionary[diagnosticKey]
        Thread.current.threadDictionary[diagnosticKey] = DiagnosticSink(emit)
        return previous
    }
    static func restoreDiagnosticSink(_ previous: Any?) {
        if let previous { Thread.current.threadDictionary[diagnosticKey] = previous }
        else { Thread.current.threadDictionary.removeObject(forKey: diagnosticKey) }
    }
    static func diagnosticLine(_ line: String) {
        print(line)
        (Thread.current.threadDictionary[diagnosticKey] as? DiagnosticSink)?.emit(line)
    }
    /// Context only: do not relax required metadata/proof parsing or expose payloads/keys.
    static func diagnosticParse<T>(stage: String, file: String, _ body: () throws -> T) rethrows -> T {
        do { return try body() }
        catch { diagnosticFailure(stage: stage, file: file, error: error); throw error }
    }
    static func diagnosticFailure(stage: String, file: String, error: Error) {
        func safe(_ value: String) -> String {
            String(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(384))
        }
        let schemaKeys: Set<String> = ["main_encrypted", "embedded_encrypted", "id", "kind", "label", "path", "name", "bundledPath", "target", "library", "dependencies", "resources"]
        func codingPath(_ keys: [CodingKey]) -> String {
            keys.map { key in
                if let index = key.intValue { return "index-\(index)" }
                return schemaKeys.contains(key.stringValue) ? key.stringValue : "<dynamic-key>"
            }.joined(separator: ".")
        }
        var detail = "", category = "operation-failed"
        switch error {
        case let DecodingError.dataCorrupted(context):
            category = "data-corrupted"; detail = " codingPath=\(codingPath(context.codingPath))"
        case let DecodingError.keyNotFound(key, context):
            category = "key-not-found"; detail = " codingPath=\(codingPath(context.codingPath + [key]))"
        case let DecodingError.typeMismatch(_, context):
            category = "type-mismatch"; detail = " codingPath=\(codingPath(context.codingPath))"
        case let DecodingError.valueNotFound(_, context):
            category = "value-not-found"; detail = " codingPath=\(codingPath(context.codingPath))"
        default: break
        }
        let domains: Set<String> = [NSCocoaErrorDomain, NSURLErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain, NSMachErrorDomain]
        var current = error as NSError
        for depth in 0..<3 {
            // Error descriptions and arbitrary userInfo can contain payloads or keys.
            // Emit only numeric codes, known domains and controlled schema categories.
            let domain = domains.contains(current.domain) ? current.domain : "other"
            let reason = current.domain == NSCocoaErrorDomain && current.code == 3840 ? "invalid-json-or-plist" : category
            diagnosticLine("signing-parse-failure stage=\(safe(stage)) file=\(safe(file)) depth=\(depth) domain=\(domain) code=\(current.code) reason=\(reason)\(detail)")
            detail = ""; category = "underlying-failure"
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = underlying
        }
    }

    static func manifest(for ipa: URL) -> URL { ipa.appendingPathExtension("mirsa-original.sha256") }
    /// Diagnostics only. No new coordination, copy, protection or durability policy.
    static func diagnosticSpan<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        let started = ProcessInfo.processInfo.systemUptime
        defer { diagnosticLine("[mirsa-time] diag41 \(name) \(String(format: "%.6f", ProcessInfo.processInfo.systemUptime - started))s") }
        do { return try body() }
        catch { diagnosticFailure(stage: name, file: "stage-operation", error: error); throw error }
    }
    static func diagnosticEnvironment(_ ipa: URL, stage: URL, label: String) {
        let started = ProcessInfo.processInfo.systemUptime
        let input = try? FileManager.default.attributesOfItem(atPath: ipa.path)
        let temp = try? FileManager.default.attributesOfItem(atPath: stage.path)
        let free = (try? stage.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        let bytes = (input?[.size] as? NSNumber)?.uint64Value ?? 0
        let protection = (input?[.protectionKey]).map { String(describing: $0) } ?? "unknown"
        let tempProtection = (temp?[.protectionKey]).map { String(describing: $0) } ?? "unknown"
        diagnosticLine("[mirsa-time] diag41 environment label=\(label) ipa-bytes=\(bytes) free-bytes=\(free ?? -1) source-protection=\(protection) stage-protection=\(tempProtection) explicit-coordination=none source-copy=none-direct-read query=\(String(format: "%.6f", ProcessInfo.processInfo.systemUptime - started))s")
    }
    static func hash(_ url: URL) throws -> String {
        let started = ProcessInfo.processInfo.systemUptime
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw RuntimeTranslationError.changedOriginal }
        let metadataSeconds = ProcessInfo.processInfo.systemUptime - started
        let openStarted = ProcessInfo.processInfo.systemUptime
        let handle = try FileHandle(forReadingFrom: url)
        let openSeconds = ProcessInfo.processInfo.systemUptime - openStarted
        var readSeconds = 0.0, shaSeconds = 0.0
        var byteCount = 0, reads = 0
        defer {
            let closeStarted = ProcessInfo.processInfo.systemUptime
            try? handle.close()
            let closeSeconds = ProcessInfo.processInfo.systemUptime - closeStarted
            if byteCount >= 1_048_576 || ProcessInfo.processInfo.systemUptime - started >= 0.05 {
                diagnosticLine("[mirsa-time] diag41 hash bytes=\(byteCount) reads=\(reads) metadata=\(String(format: "%.6f", metadataSeconds))s open=\(String(format: "%.6f", openSeconds))s read=\(String(format: "%.6f", readSeconds))s sha=\(String(format: "%.6f", shaSeconds))s close=\(String(format: "%.6f", closeSeconds))s total=\(String(format: "%.6f", ProcessInfo.processInfo.systemUptime - started))s")
            }
        }
        var digest = SHA256()
        while true {
            let readStarted = ProcessInfo.processInfo.systemUptime
            let block = try handle.read(upToCount: 1_048_576)
            readSeconds += ProcessInfo.processInfo.systemUptime - readStarted
            reads += 1
            guard let block, !block.isEmpty else { break }
            byteCount += block.count
            let shaStarted = ProcessInfo.processInfo.systemUptime
            digest.update(data: block)
            shaSeconds += ProcessInfo.processInfo.systemUptime - shaStarted
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
    @discardableResult static func pin(_ ipa: URL) throws -> String {
        let actual = try hash(ipa), sidecar = manifest(for: ipa)
        let sidecarStarted = ProcessInfo.processInfo.systemUptime
        defer { diagnosticLine("[mirsa-time] diag41 pin-sidecar-read-or-atomic-protected-write \(String(format: "%.6f", ProcessInfo.processInfo.systemUptime - sidecarStarted))s") }
        if FileManager.default.fileExists(atPath: sidecar.path) {
            let values = try sidecar.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? Int.max) <= 128,
                  try String(contentsOf: sidecar, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == actual else {
                throw RuntimeTranslationError.changedOriginal
            }
        } else {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: sidecar.path)) != nil { throw RuntimeTranslationError.changedOriginal }
            try Data((actual + "\n").utf8).write(to: sidecar, options: [.atomic, .completeFileProtection])
        }
        return actual
    }
    static func verify(_ ipa: URL, expected: String) throws {
        guard try hash(ipa) == expected else { throw RuntimeTranslationError.changedOriginal }
    }
}

/// All filesystem edits are isolated until a complete dictionary and safe injection exist.
/// Network tasks return values only; timeout cannot leave a task mutating/deleting staging files.
enum RuntimeArabicPipeline {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result<RuntimeTranslationPackage, Error>?
        func set(_ result: Result<RuntimeTranslationPackage, Error>) { lock.lock(); value = result; lock.unlock() }
        func get() -> Result<RuntimeTranslationPackage, Error>? { lock.lock(); defer { lock.unlock() }; return value }
    }
    #if DEBUG
    /// Constructs an encrypted Mach-O fixture, then exercises the real production gate.
    static func encryptedFixtureNotice() -> String {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("encrypted-ui-" + UUID().uuidString).appendingPathComponent("Encrypted.app")
        defer { try? fm.removeItem(at: dir.deletingLastPathComponent()) }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var binary = Data(repeating: 0, count: 56)
            func put(_ value: UInt32, _ offset: Int) {
                for i in 0..<4 { binary[offset + i] = UInt8(truncatingIfNeeded: value >> (i * 8)) }
            }
            put(0xFEEDFACF, 0); put(0x0100000C, 4); put(1, 16); put(24, 20)
            put(0x2C, 32); put(24, 36); put(1, 48)
            try binary.write(to: dir.appendingPathComponent("Main"))
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Main", "CFBundleIdentifier": "com.mirsa.encrypted-fixture"],
                format: .binary, options: 0).write(to: dir.appendingPathComponent("Info.plist"))
            return applyBlocking(app: dir) ?? RuntimeArabicText.failed
        } catch { return RuntimeArabicText.failed }
    }
    #endif
    static var bundledDylib: URL? { Bundle.main.url(forResource: "MirsaTranslate", withExtension: "dylib", subdirectory: "RuntimeTranslationAssets") }

    static func applyBlocking(app: URL, translator: RuntimeDictionaryTranslating = RuntimeArabicBackendTranslator(),
                              dylib: URL? = bundledDylib, timeout: TimeInterval = 300,
                              originalRevision: String? = nil, bundleIDOverride: String? = nil,
                              progress: RuntimeTranslationProgressSink? = nil) -> String? {
        do {
            return try applyRequired(app: app, translator: translator, dylib: dylib, timeout: timeout,
                                     originalRevision: originalRevision, bundleIDOverride: bundleIDOverride,
                                     progress: progress)
        } catch { return error.localizedDescription }
    }

    /// A requested signing feature is mandatory. Only diagnostic callers use the notice wrapper.
    static func failure(_ error: Error) -> Error {
        if let tagged = error as? RuntimeTranslationStageError {
            let base = failure(tagged.underlying).localizedDescription
            // Never forward arbitrary localized errors (including native tool stderr).
            let publicNotices = [RuntimeArabicText.encrypted, RuntimeArabicText.signIn, RuntimeArabicText.unavailable]
            let notice = publicNotices.contains(base) ? base : tagged.stage.notice
            var diagnostic = tagged.stage.code
            if let transport = tagged.underlying as? URLError {
                diagnostic += " URL " + String(transport.code.rawValue)
            } else if case RuntimeTranslationError.httpStatus(let status) = tagged.underlying,
                      (100...599).contains(status) {
                diagnostic += " HTTP " + String(status)
            } else if case DiscoveryAuthError.httpStatus(let status) = tagged.underlying,
                      (100...599).contains(status) {
                diagnostic += " HTTP " + String(status)
            } else if let scan = tagged.underlying as? RuntimeTranslationScanError {
                switch scan {
                case .encrypted: diagnostic += " ENCRYPTED"
                case .malformed: diagnostic += " MALFORMED"
                case .tooLarge: diagnostic += " LIMIT"
                case .invalidApp: diagnostic += " APP"
                }
            }
            return SideloadError.message(notice + "\n[" + diagnostic + "]")
        }
        if let known = error as? SideloadError { return known }
        switch error {
        case RuntimeTranslationScanError.encrypted: return SideloadError.message(RuntimeArabicText.encrypted)
        case DiscoveryAuthError.httpStatus: return SideloadError.message(RuntimeArabicText.failed)
        case is DiscoveryAuthError, RuntimeTranslationError.httpStatus(401): return SideloadError.message(RuntimeArabicText.signIn)
        case RuntimeTranslationError.notConfigured: return SideloadError.message(RuntimeArabicText.unavailable)
        default: return SideloadError.message(RuntimeArabicText.failed)
        }
    }

    /// Validate actual filesystem state and parsed Mach-O dependencies, never a notice or substring.
    /// Used before transactional commit AND again after the Rust signer, before any export/install.
    @discardableResult static func verifyInstalled(app: URL, revision: String, bundleID: String,
                                                  expectedConfiguration: String? = nil) throws -> String {
        do {
            let fm = FileManager.default
            let arabic = app.appendingPathComponent("ar.lproj")
            let arabicValues = try arabic.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard arabicValues.isDirectory == true, arabicValues.isSymbolicLink != true else {
                throw RuntimeTranslationError.invalid
            }
            let frameworks = app.appendingPathComponent("Frameworks")
            let dylib = frameworks.appendingPathComponent("MirsaTranslate.dylib")
            let config = frameworks.appendingPathComponent("MirsaTranslations.json")
            for path in [app, frameworks, dylib, config] {
                guard (try? fm.destinationOfSymbolicLink(atPath: path.path)) == nil else { throw RuntimeTranslationError.invalid }
            }
            let attrs = try config.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard attrs.isRegularFile == true, let size = attrs.fileSize, size > 0, size <= 8 * 1_048_576,
                  let object = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any],
                  object["revision"] as? String == revision,
                  let table = object["translations"] as? [String: String],
                  (try dylib.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { throw RuntimeTranslationError.invalid }
            let online = RuntimeArabicBackendTranslator.validOnline(object["online"] as? [String: String], bundleID: bundleID, revision: revision)
            // An empty dictionary verifies only with a pending-review marker
            // and a valid online capability: the texts are queued and the
            // online capability delivers them after reopen. An empty
            // dictionary with no pending-review marker, or no online
            // capability, never verifies.
            let bootstrap = RuntimeTranslationBootstrap.validConfiguration(object["bootstrap"] as? [String: Any], bundle: bundleID, revision: revision)
            guard !table.isEmpty || (object["pendingReview"] as? Bool == true && (online != nil || bootstrap)) else { throw RuntimeTranslationError.invalid }
            if object["bootstrap"] != nil && !bootstrap { throw RuntimeTranslationError.invalid }
            if object["online"] != nil {
                guard online != nil, table.allSatisfy({ ArabicIPALocalizer.acceptable(source: $0.key, translated: $0.value) }) else {
                    throw RuntimeTranslationError.invalid
                }
            } else {
                guard table.allSatisfy({ ArabicIPALocalizer.acceptable(source: $0.key, translated: $0.value) }) else {
                    throw RuntimeTranslationError.invalid
                }
            }
            if let keys = object["keys"] as? [String: [String: String]] {
                var keyCount = 0
                for (_, entries) in keys {
                    for (_, value) in entries {
                        keyCount += 1
                        guard keyCount <= 20_000, !value.isEmpty, value.count <= 4096,
                              value.range(of: "[\\u0600-\\u06ff]", options: .regularExpression) != nil else {
                            throw RuntimeTranslationError.invalid
                        }
                    }
                }
            } else if object["keys"] != nil {
                throw RuntimeTranslationError.invalid
            }
            let info = try IPAEditorService.info(in: app)
            guard let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty,
                  !executable.contains("/"), !executable.contains("\\"), executable != ".", executable != ".." else { throw RuntimeTranslationError.invalid }
            let loads = try IPAEditorService.dependencies(of: app.appendingPathComponent(executable))
            guard loads.filter({ $0 == "@loader_path/Frameworks/MirsaTranslate.dylib" }).count == 1 else { throw RuntimeTranslationError.invalid }
            try IPAEditorService.run("validate", input: dylib)
            let actual = try RuntimeOriginalIPA.hash(config)
            if let expectedConfiguration, actual != expectedConfiguration { throw RuntimeTranslationError.invalid }
            return actual
        } catch { throw failure(RuntimeTranslationStageError.at(error, .verify)) }
    }

    /// Use the same account-scoped reviewed table for static resources and runtime hooks.
    /// Never make a second provider request or treat static localization as a runtime substitute.
    static func writeStaticArabic(app: URL, table: [String: String]) throws {
        // An empty table writes an empty ar.lproj and declares the Arabic
        // localization; NSBundle falls back to English for every missing key,
        // so nothing English is ever staged as Arabic. The merge stage never
        // fails on an empty table: signing continues with the dylib and the
        // online capability, and the Arabic arrives after reopen.
        let policy = ArabicIPALocalizer.ScanPolicy.unbounded(textFilter: RuntimeTranslationScanner.safeText)
        let scan = try ArabicIPALocalizer.scan(app: app, policy: policy)
        if !scan.hasArabic {
            let values: [String: String] = Dictionary(uniqueKeysWithValues: scan.items.compactMap { item in
                table[item.text].map { (item.id, $0) }
            })
            // Only write ar.lproj when at least one real translation exists for
            // these files; an empty write would stage English values as Arabic.
            if !values.isEmpty, case .failed = ArabicIPALocalizer.write(scan: scan, translations: values, app: app) {
                throw RuntimeTranslationError.invalid
            }
        }
        let arabic = app.appendingPathComponent("ar.lproj", isDirectory: true)
        let fm = FileManager.default
        guard (try? fm.destinationOfSymbolicLink(atPath: arabic.path)) == nil else {
            throw RuntimeTranslationError.invalid
        }
        // Apps made entirely of code literals can have no string resource plans.
        if !fm.fileExists(atPath: arabic.path) {
            try fm.createDirectory(at: arabic, withIntermediateDirectories: false)
            try PropertyListSerialization.data(fromPropertyList: table, format: .xml, options: 0)
                .write(to: arabic.appendingPathComponent("Localizable.strings"), options: .atomic)
        }
        try ArabicIPALocalizer.addLocalization(app.appendingPathComponent("Info.plist"))
    }

    static func applyRequired(app: URL, translator: RuntimeDictionaryTranslating = RuntimeArabicBackendTranslator(),
                              dylib: URL? = bundledDylib, timeout: TimeInterval = 300,
                              originalRevision: String? = nil, bundleIDOverride: String? = nil,
                              progress: RuntimeTranslationProgressSink? = nil,
                              scan: RuntimeTranslationScanner.Scan? = nil) throws -> String {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("runtime-ar-" + UUID().uuidString)
        defer { if fm.fileExists(atPath: work.path) { try? fm.removeItem(at: work) } }
        var stage = RuntimeTranslationStage.scan
        do {
            // Single scan per signing (patch #7): the caller (prepare())
            // scans once, AFTER every modification (bundle ID, name,
            // injections, icon), and passes the result in — the dictionary
            // is built from the final app's texts, never from a
            // pre-modification fingerprint. A nil scan (diagnostic callers,
            // tests) scans here, same as before.
            let scan = try scan ?? RuntimeTranslationScanner.scan(app: app, progress: { found, fraction in
                progress?.report(RuntimeTranslationProgress(phase: .scanning, textsFound: found,
                                                            translated: 0, refreshPages: 0, scanFraction: fraction))
            })
            progress?.report(RuntimeTranslationProgress(phase: .scanning, textsFound: scan.items.count,
                                                        translated: 0, refreshPages: 0, scanFraction: 1))
            stage = .metadata
            let revision = originalRevision ?? scan.revision
            guard revision.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw RuntimeTranslationError.invalid }
            let info = try IPAEditorService.info(in: app)
            guard let bundleID = bundleIDOverride ?? (info["CFBundleIdentifier"] as? String), IPAEditorService.validBundleID(bundleID),
                  let executable = info["CFBundleExecutable"] as? String,
                  !executable.isEmpty, !executable.contains("/"), executable != ".", executable != ".." else {
                throw RuntimeTranslationError.invalid
            }
            // Create and durably bind a unique artifact proof BEFORE any issuance attempt.
            // Test translators remain isolated from live account storage and keychain.
            var bootstrap: [String: Any]?
            if translator is RuntimeArabicBackendTranslator, let endpoint = RuntimeArabicBackendTranslator.defaultEndpoint() {
                let intent = try RuntimeTranslationBootstrap.create(bundle: bundleID, revision: revision, items: scan.items, endpoint: endpoint)
                bootstrap = try RuntimeTranslationBootstrap.configuration(intent)
            }
            let translationSource: RuntimeDictionaryTranslating
            if bootstrap != nil, var backend = translator as? RuntimeArabicBackendTranslator {
                backend.persistLegacyOutbox = false
                translationSource = backend
            } else { translationSource = translator }
            let box = Box(), semaphore = DispatchSemaphore(value: 0)
            let task = Task.detached {
                do { box.set(.success(try await translationSource.dictionary(bundleID: bundleID, revision: revision, items: scan.items, progress: progress))) }
                catch { box.set(.failure(error)) }
                semaphore.signal()
            }
            stage = .wait
            let finished = semaphore.wait(timeout: .now() + timeout) == .success
            if !finished { task.cancel() }
            let package: RuntimeTranslationPackage
            if finished, let result = box.get() {
                stage = .dictionary
                switch result {
                case .success(let value): package = value
                case .failure(let error):
                    guard bootstrap != nil else { throw error }
                    package = RuntimeTranslationPackage(translations: [:], dictionaryErrors: ["bootstrap_pending"])
                }
            } else {
                guard bootstrap != nil else { throw RuntimeTranslationError.timeout }
                package = RuntimeTranslationPackage(translations: [:], dictionaryErrors: ["bootstrap_pending"])
            }
            stage = .merge
            let allowed = Dictionary(scan.items.map { ($0.text, $0.text) }, uniquingKeysWith: { first, _ in first })
            var table: [String: String] = [:]
            for (source, value) in package.translations where allowed[source] != nil {
                if ArabicIPALocalizer.acceptable(source: source, translated: value),
                   value.range(of: "[\\u0600-\\u06ff]", options: .regularExpression) != nil {
                    table[source] = value
                }
            }
            let online = RuntimeArabicBackendTranslator.validOnline(package.online, bundleID: bundleID, revision: revision)
            if let canonical = package.canonicalDictionary, online != nil,
               canonical.bundleID == bundleID, canonical.revision == revision {
                // Canonical entries overwrite provider translations when
                // present. A mismatched bundle/revision or an unsafe entry
                // is skipped, never fatal: signing continues with the
                // provider table (or an empty table plus the online
                // capability, which delivers the Arabic after reopen).
                for (source, value) in canonical.translations {
                    guard RuntimeArabicBackendTranslator.safeCanonicalEntry(source: source, value: value) else { continue }
                    table[source] = value
                }
            }
            // Signing never stops because of translation (standing rule).
            // At-signing Gemini is a bounded fast attempt (patch #5): the
            // translator first fetches stored translations, then tries
            // Gemini for the still-untranslated visible texts (at most 8
            // groups / 20s, stopping on the first deferred or failed
            // group). Anything left completes after installation from
            // inside the signed app (the dylib's missing path reports every
            // untranslated text it renders; the server queues it and the
            // watcher loop translates it, so the Arabic arrives OTA on the
            // next refresh). The user sees the queued notice whenever any
            // scanned text has no embedded translation yet — that is the
            // normal case for a first signing when Gemini is unavailable,
            // not a failure. Only a missing account/activation, before this
            // point, stops signing.
            let pendingReview = (online == nil && bootstrap != nil) || ((online != nil || bootstrap != nil) && scan.items.contains { table[$0.text] == nil })
            // Key-based map alongside the text-based table: NSBundle lookups arrive
            // by localization key (opaque keys, SwiftUI catalogs), so the dylib can
            // answer by key first and fall back to the resolved English text.
            var keys: [String: [String: String]] = [:]
            var keyCount = 0
            for (tableName, entries) in scan.keyedTexts where keyCount < 20_000 {
                for (key, source) in entries {
                    guard let value = table[source] else { continue }
                    if keys[tableName]?[key] == nil {
                        keys[tableName, default: [:]][key] = value
                        keyCount += 1
                        // The key map is capped, never fatal: extra keys are
                        // still answered through the text-based table.
                        if keyCount >= 20_000 { break }
                    }
                }
            }
            stage = .injection
            guard let dylib, (try dylib.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).isRegularFile == true,
                  (try dylib.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw RuntimeTranslationError.notConfigured }
            stage = .copy
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let copy = work.appendingPathComponent(app.lastPathComponent)
            try fm.copyItem(at: app, to: copy)
            let frameworks = copy.appendingPathComponent("Frameworks")
            if (try? frameworks.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { throw RuntimeTranslationError.invalid }
            let config = frameworks.appendingPathComponent("MirsaTranslations.json")
            guard !fm.fileExists(atPath: config.path),
                  (try? fm.destinationOfSymbolicLink(atPath: config.path)) == nil else { throw RuntimeTranslationError.invalid }
            // Mach-O bind/fixup ordinals refer to the original dependency order.
            // Translation is additive, never prepend its dylib ahead of those slots.
            stage = .injection
            let originalDependencies = try IPAEditorService.dependencies(of: copy.appendingPathComponent(executable))
            try IPAEditorService.run("inject", input: copy, executable: executable, libraries: [dylib], newFirst: false)
            guard try IPAEditorService.dependencies(of: copy.appendingPathComponent(executable)) ==
                    originalDependencies + ["@loader_path/Frameworks/MirsaTranslate.dylib"] else {
                throw RuntimeTranslationError.invalid
            }
            stage = .config
            var dictionary: [String: Any] = ["translations": table, "substrings": [:], "regex": [], "revision": revision]
            if !keys.isEmpty { dictionary["keys"] = keys }
            if let bootstrap { dictionary["bootstrap"] = bootstrap }
            if let online { dictionary["online"] = online }  // full scoped dictionary stays embedded: first frame is Arabic
            if pendingReview { dictionary["pendingReview"] = true }
            // Record WHY the dictionary is empty, when it is: the signed IPA
            // itself carries the diagnosis for the next inspection.
            if let firstError = package.dictionaryErrors.first { dictionary["dictionaryError"] = firstError }
            // A 50k-entry dictionary serializes past the dylib's 8MiB
            // embedded-config bound. Never fail signing on config size:
            // drop the key map first (keys are still answered through the
            // text-based table), then truncate the translations table to
            // the largest alphabetically sorted prefix that fits. Whatever
            // is cut still ships in the static .strings files and arrives
            // through the paged dylib refresh after reopen. The prefix is
            // found by binary search (~16 serializations), never by
            // dropping one entry at a time.
            var data = try JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys])
            if data.count > 8 * 1_048_576 {
                dictionary.removeValue(forKey: "keys")
                data = try JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys])
            }
            if data.count > 8 * 1_048_576, let fullTable = dictionary["translations"] as? [String: String] {
                let sortedKeys = fullTable.keys.sorted()
                var low = 0, high = sortedKeys.count
                while low < high {
                    let mid = (low + high + 1) / 2
                    var prefix: [String: String] = [:]
                    prefix.reserveCapacity(mid)
                    for key in sortedKeys.prefix(mid) { prefix[key] = fullTable[key] }
                    dictionary["translations"] = prefix
                    data = try JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys])
                    if data.count <= 8 * 1_048_576 { low = mid } else { high = mid - 1 }
                }
                var prefix: [String: String] = [:]
                for key in sortedKeys.prefix(low) { prefix[key] = fullTable[key] }
                dictionary["translations"] = prefix
                data = try JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys])
            }
            guard data.count <= 8 * 1_048_576 else { throw RuntimeTranslationError.invalid }
            try data.write(to: config, options: [.atomic, .completeFileProtection])
            try writeStaticArabic(app: copy, table: table)
            stage = .verify
            try verifyInstalled(app: copy, revision: revision, bundleID: bundleID)
            // Original .ipa is not involved in this swap, and remains reusable with toggle off.
            stage = .commit
            let backup = work.appendingPathComponent("untranslated.app")
            try fm.moveItem(at: app, to: backup)
            do { try fm.moveItem(at: copy, to: app) }
            catch { try fm.moveItem(at: backup, to: app); throw error }
            if online == nil && bootstrap != nil { return RuntimeTranslationBootstrap.pendingNotice }
            if pendingReview { return RuntimeArabicText.queued }
            return online == nil ? RuntimeArabicText.offline : ArabicTranslateText.applied
        } catch { throw failure(RuntimeTranslationStageError.at(error, stage)) }
    }
}

/// A release must explicitly configure a reviewed HTTPS endpoint; this branch has no live deployment.
struct RuntimeArabicBackendTranslator: RuntimeDictionaryTranslating {
    /// Public endpoint only. Every signing operation obtains an account-scoped grant automatically.
    /// Manual owner test sessions are never used by the user signing path.
    var endpoint: URL? = RuntimeArabicBackendTranslator.defaultEndpoint()
    var tokenProvider: DiscoveryTokenProvider? = nil
    var persistLegacyOutbox = true
    static func defaultEndpoint() -> URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "MirsaRuntimeTranslationEndpoint") as? String,
              !raw.isEmpty else { return nil }
        return URL(string: raw)
    }
    var http: RuntimeTranslationHTTP = RuntimeTranslationHTTP()
    func dictionary(bundleID: String, revision: String, items: [ArabicIPALocalizer.Item]) async throws -> RuntimeTranslationPackage {
        try await dictionary(bundleID: bundleID, revision: revision, items: items, progress: nil)
    }

    /// Fast at-signing Gemini attempt budget (patch #5): at most 8 groups
    /// (<=128 items / <=8192 chars each, <=1024 texts) and 20 seconds
    /// wall-clock. The attempt stops on the first deferred or failed group;
    /// the rest completes OTA after install through the dylib missing path.
    static let fastAttemptMaxGroups = 8
    static let fastAttemptBudgetSeconds: TimeInterval = 20
    static func fastAttemptGroups(_ items: [ArabicIPALocalizer.Item]) -> [[ArabicIPALocalizer.Item]] {
        var groups: [[ArabicIPALocalizer.Item]] = [], current: [ArabicIPALocalizer.Item] = [], chars = 0
        for item in items {
            // Never flush an empty group: a lone over-8192-char item starts
            // its own group instead of emitting an empty one first.
            if !current.isEmpty && (current.count == 128 || chars + item.text.utf16.count > 8192) { groups.append(current); current = []; chars = 0 }
            current.append(item); chars += item.text.utf16.count
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }
    /// Stable per-group failure token for the signed package. Status codes
    /// and error kinds only; never URLs, bodies or credentials.
    private static func dictionaryErrorLabel(_ error: Error) -> String {
        guard let e = error as? RuntimeTranslationError else { return "error" }
        switch e {
        case .httpStatus(let code): return "http_\(code)"
        case .network: return "network"
        case .timeout: return "timeout"
        case .invalid: return "invalid_response"
        case .notConfigured: return "not_configured"
        case .changedOriginal: return "changed_original"
        }
    }

    func dictionary(bundleID: String, revision: String, items: [ArabicIPALocalizer.Item],
                    progress: RuntimeTranslationProgressSink?) async throws -> RuntimeTranslationPackage {
        var stage = RuntimeTranslationStage.endpoint
        do {
            // Persist before network/auth refresh. An expired saved session still supplies
            // only the local ownership partition, never server authorization.
            if persistLegacyOutbox, let saved = KeychainSessionStore().load(), let owner = try? ForgeClient.fixUserID(saved.accessToken) {
                try RuntimeTranslationRetry.persist(account: owner, bundle: bundleID, revision: revision, items: items)
            }
            guard let endpoint, endpoint.scheme == "https", endpoint.host != nil, endpoint.user == nil,
                  endpoint.password == nil, endpoint.query == nil, endpoint.fragment == nil,
                  DiscoveryURLPolicy.isSafe(endpoint) else { throw RuntimeTranslationError.notConfigured }
            let auth: DiscoveryTokenProvider = tokenProvider ?? DiscoveryAuthClient(projectURL: URL(string: WebBackendConfig.defaultProject)!,
                publishableKey: WebBackendConfig.defaultPublishableKey, store: KeychainSessionStore(), http: SafeMetadataHTTP(), existingOnly: true)
            stage = .auth
            var token = try await auth.token(forceRefresh: false)
            stage = .identity
            let account = try ForgeClient.fixUserID(token)
            if persistLegacyOutbox { try RuntimeTranslationRetry.persist(account: account, bundle: bundleID, revision: revision, items: items) }
            let defaults = UserDefaults.standard
            let installKey = "MirsaRuntimeInstallationClaim25"
            let installation = defaults.string(forKey: installKey) ?? UUID().uuidString.lowercased()
            defaults.set(installation, forKey: installKey)
            let issue: [String: Any] = ["action": "issue", "consent": true, "bundleId": bundleID,
                                      "revision": revision, "installationId": installation]
            let issued: [String: Any]
            stage = .issue
            do { issued = try await http.post(endpoint, token: token, object: issue) }
            catch RuntimeTranslationError.httpStatus(401) {
                stage = .auth
                token = try await auth.token(forceRefresh: true)
                stage = .identity
                guard try ForgeClient.fixUserID(token) == account else { throw RuntimeTranslationError.invalid }
                stage = .issue
                issued = try await http.post(endpoint, token: token, object: issue)
            }
            stage = .activation
            guard let online = Self.validOnline(issued["online"] as? [String: String], bundleID: bundleID, revision: revision),
                  let activation = online["activation"],
                  activationScope(activation, account: account, bundle: bundleID, revision: revision, installation: installation,
                                  capability: online["token"] ?? "") else { throw RuntimeTranslationError.invalid }
            // Stored translations first (patch #4, revised): signing NEVER
            // waits for queue submission. The dictionary request returns
            // fast with the translations already stored for this
            // bundle/revision (paged canonical refresh below); signing
            // then completes without sending every group to the queue.
            // NusaNX proved the old design fatal: ~400 groups x 0.6-0.9s
            // ate the 300s signing window, and iOS killed the signing
            // task when it went to the background mid-submission.
            // Texts not queued at signing complete after installation
            // from inside the signed app: the dylib's missing path
            // reports every untranslated text it renders, in batches
            // (<=16 per flush, <=2048 chars, <=128/min), and the server
            // queues each reported text durably before any provider call,
            // so the watcher loop translates it and it arrives OTA on the
            // next refresh. A text that fails to report stays pending
            // (up to 4 attempts with backoff) and is re-reported on every
            // render until it is translated, so no group is ever lost.
            // Fast Gemini attempt (patch #5): the stored-only refresh
            // alone leaves a first launch English for every text with no
            // stored translation. Try Gemini first for the visible texts,
            // but bounded (see fastAttemptMaxGroups /
            // fastAttemptBudgetSeconds above) and never blocking signing:
            // any failure, timeout or quota refusal falls back to
            // stored-only and the rest arrives OTA. A first launch is
            // Arabic for the visible texts whenever Gemini is available.
            stage = .refresh
            try Task.checkCancellation()
            let scannedTexts = Set(items.map { $0.text })
            progress?.report(RuntimeTranslationProgress(phase: .refreshing, textsFound: items.count,
                                                        translated: 0, refreshPages: 0))
            let canonical: RuntimeCanonicalDictionary?
            if let capability = online["token"] {
                // Paginated canonical refresh: the server returns one page
                // at a time (5000 entries per page, each page byte-bounded
                // under the 8MiB transport cap); page until nextCursor is
                // null so a 50k-entry dictionary arrives in full. The
                // refresh is precedence-only: a failed, timed-out or
                // mismatched refresh must not stop signing. Reviewed
                // canonical entries are the embedded table: a Muse
                // correction (provenance "muse") wins over Gemini output,
                // like Kat's. A new app with no stored entries signs with
                // an empty table plus the online capability, and the Arabic
                // arrives after reopen through the missing path.
                stage = .canonical
                canonical = try? await Self.refreshCanonicalPages(http: http, endpoint: endpoint, token: capability,
                    activation: activation, bundleID: bundleID, revision: revision, scannedTexts: scannedTexts,
                    onPage: { pages, translated, total in
                        progress?.report(RuntimeTranslationProgress(phase: .refreshing, textsFound: items.count,
                                                                    translated: translated, refreshPages: pages, refreshTotal: total))
                    })
            } else {
                canonical = nil
            }
            let stored = canonical?.translations ?? [:]
            let storedForScan = stored.keys.filter { scannedTexts.contains($0) }.count
            var translations: [String: String] = [:]
            var receipts: [[String: Any]] = [], reasons: [String] = [], errors: [String] = []
            let missing = items.filter { RuntimeTranslationScanner.safeText($0.text) &&
                !RuntimeTranslationScanner.isCodeLike($0.text) && stored[$0.text] == nil }
            if !missing.isEmpty {
                stage = .dictionary
                let groups = Self.fastAttemptGroups(missing)
                let totalGroups = min(groups.count, Self.fastAttemptMaxGroups)
                let attemptStart = Date()
                for (groupIndex, group) in groups.prefix(Self.fastAttemptMaxGroups).enumerated() {
                    guard Date().timeIntervalSince(attemptStart) < Self.fastAttemptBudgetSeconds else { break }
                    try Task.checkCancellation()
                    do {
                        let response = try await http.post(endpoint, token: token, activation: activation, object: [
                            "action": "dictionary", "consent": true, "bundleId": bundleID, "revision": revision,
                            "items": group.map { ["id": $0.id, "text": $0.text] }
                        ])
                        guard response["bundleId"] as? String == bundleID, response["revision"] as? String == revision,
                              let map = response["translations"] as? [String: String] else { throw RuntimeTranslationError.invalid }
                        if let deferred = response["deferred"] as? String {
                            if let verified = Self.acceptedDeferredReceipt(response, bundleID: bundleID,
                                revision: revision, sources: group.map(\.text)) { receipts += verified; reasons.append(deferred) }
                            else { reasons.append(deferred) }
                        } else if let verified = Self.queueReceipt(response, sources: group.map(\.text)) { receipts += verified }
                        for item in group {
                            if let value = map[item.id], ArabicIPALocalizer.isArabicTranslation(source: item.text, translated: value) { translations[item.text] = value }
                        }
                        // Each finished group advances the bar (patch #7):
                        // the log line shows the new translated count and
                        // the bar moves 0.7→1.0 across the attempt.
                        progress?.report(RuntimeTranslationProgress(phase: .translating, textsFound: items.count,
                            translated: storedForScan + translations.count, refreshPages: 0,
                            geminiGroupsDone: groupIndex + 1, geminiGroupsTotal: totalGroups))
                        // Provider throttled, out of quota or empty: further
                        // groups would only burn time and free quota. Stop
                        // the attempt; the rest is OTA.
                        if response["deferred"] as? String != nil { break }
                    } catch let cancellation as CancellationError { throw cancellation }
                    catch {
                        // Fail-fast: a dead endpoint must not eat the
                        // signing window. The texts stay queued server-side
                        // (the queue RPC runs before the provider call) and
                        // arrive OTA after install.
                        errors.append(Self.dictionaryErrorLabel(error))
                        break
                    }
                }
            }
            progress?.report(RuntimeTranslationProgress(phase: .done, textsFound: items.count,
                translated: storedForScan + translations.count, refreshPages: 0, deferredReason: reasons.first))
            return RuntimeTranslationPackage(translations: translations, online: online, queueReceipts: receipts,
                deferredReasons: reasons, canonicalDictionary: canonical, dictionaryErrors: errors)
        } catch { throw RuntimeTranslationStageError.at(error, stage) }
    }

    static func safeCanonicalEntry(source: String, value: String) -> Bool {
        // No length cap on the translation value either (the old 1024 cap
        // silently dropped every long canonical translation). The remaining
        // guards still apply: safe source, acceptable translation, Arabic
        // present, no CJK.
        RuntimeTranslationScanner.safeText(source) &&
            ArabicIPALocalizer.acceptable(source: source, translated: value) &&
            value.range(of: "[\\u0600-\\u06ff]", options: .regularExpression) != nil &&
            value.range(of: "[\\u3400-\\u9fff\\uf900-\\ufaff\\u3040-\\u30ff\\uac00-\\ud7af]", options: .regularExpression) == nil
    }

    static func canonicalDictionary(_ response: [String: Any], bundleID: String,
                                    revision: String) throws -> RuntimeCanonicalDictionary {
        guard response["bundleId"] as? String == bundleID, response["revision"] as? String == revision,
              let entries = response["entries"] as? [[String: Any]] else {
            throw RuntimeTranslationError.invalid
        }
        var table: [String: String] = [:], seen = Set<String>()
        for entry in entries {
            guard let source = entry["source"] as? String, let value = entry["translation"] as? String,
                  let provenance = entry["provenance"] as? String,
                  let version = entry["version"] as? NSNumber,
                  CFGetTypeID(version) != CFBooleanGetTypeID(), version.doubleValue.isFinite,
                  version.doubleValue >= 1, version.doubleValue.rounded(.down) == version.doubleValue,
                  seen.insert(source).inserted, safeCanonicalEntry(source: source, value: value) else {
                throw RuntimeTranslationError.invalid
            }
            guard provenance == "kat" || provenance == "muse" else { continue }
            table[source] = value
        }
        return RuntimeCanonicalDictionary(bundleID: bundleID, revision: revision, translations: table)
    }
    /// Paged canonical refresh: one page per request (5000 entries, each
    /// page byte-bounded server-side under the 8MiB transport cap), until
    /// nextCursor is null. Each page is validated through
    /// canonicalDictionary; a failed page aborts the whole refresh (the
    /// caller treats it as no canonical dictionary, never a partial one).
    /// The 1000-page guard is loop safety only (1000 x 5000 = 5M entries).
    /// onPage reports (pages fetched, stored translations for the scanned
    /// texts so far, server total) after every page, for live progress.
    static func refreshCanonicalPages(http: RuntimeTranslationHTTP, endpoint: URL, token: String,
                                      activation: String, bundleID: String, revision: String,
                                      configuration: URLSessionConfiguration = .ephemeral,
                                      scannedTexts: Set<String> = [],
                                      onPage: ((Int, Int, Int) -> Void)? = nil) async throws -> RuntimeCanonicalDictionary {
        var table: [String: String] = [:]
        var cursor: String? = nil
        var pages = 0
        var seenCursors = Set<String>()
        for _ in 0..<1000 {
            var object: [String: Any] = ["action": "refresh", "consent": true, "bundleId": bundleID, "revision": revision, "limit": 5000]
            if let cursor { object["cursor"] = cursor }
            let response = try await http.post(endpoint, token: token, activation: activation, object: object, configuration: configuration)
            let page = try Self.canonicalDictionary(response, bundleID: bundleID, revision: revision)
            for (source, value) in page.translations { table[source] = value }
            pages += 1
            let scanned = scannedTexts.isEmpty ? table.count : table.keys.filter { scannedTexts.contains($0) }.count
            onPage?(pages, scanned, response["total"] as? Int ?? 0)
            guard let next = response["nextCursor"] as? String, !next.isEmpty else {
                return RuntimeCanonicalDictionary(bundleID: bundleID, revision: revision, translations: table)
            }
            // A repeated cursor cannot make progress. Reject cycles before
            // another request, rather than spending the 1000-page safety budget.
            guard seenCursors.insert(next).inserted else { throw RuntimeTranslationError.invalid }
            cursor = next
        }
        throw RuntimeTranslationError.invalid
    }
    func activationScope(_ token: String, account: UUID, bundle: String, revision: String,
                                 installation: String, capability: String) -> Bool {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return false }
        var text = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let bytes = Data(base64Encoded: text),
              let claims = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else { return false }
        // Server verifies the signature; these checks prevent accepting any response for another scope/account.
        let hash = SHA256.hash(data: Data(capability.utf8)).map { String(format: "%02x", $0) }.joined()
        return (claims["sub"] as? String).flatMap(UUID.init(uuidString:)) == account &&
            claims["iss"] as? String == "urn:mirsa:translation25" &&
            claims["aud"] as? String == "mirsa-translated-app" &&
            claims["bundleId"] as? String == bundle && claims["revision"] as? String == revision &&
            claims["installationId"] as? String == installation && claims["capHash"] as? String == hash
    }
    /// A deferred result is successful only when this exact app/revision's complete
    /// public source set has a durable, versioned review receipt. No provider fallback.
    static func acceptedDeferredReceipt(_ response: [String: Any], bundleID: String,
                                        revision: String, sources: [String]) -> [[String: Any]]? {
        guard response["bundleId"] as? String == bundleID,
              response["revision"] as? String == revision,
              response["translations"] is [String: String],
              let reason = response["deferred"] as? String,
              ["provider_429", "provider_503", "provider_throttled", "kat_review_required", "provider_empty"].contains(reason)
        else { return nil }
        return queueReceipt(response, sources: sources)
    }
    /// Only a scoped committed label + durable outbox review counts as a designed fallback.
    static func queueReceipt(_ response: [String: Any], sources: [String]) -> [[String: Any]]? {
        guard let queue = response["queue"] as? [String: Any], queue["persisted"] as? Bool == true,
              let entries = queue["entries"] as? [[String: Any]], entries.count == Set(sources).count else { return nil }
        var seen = Set<String>()
        for entry in entries {
            guard let source = entry["source"] as? String, Set(sources).contains(source), seen.insert(source).inserted,
                  let label = entry["labelId"] as? String, UUID(uuidString: label) != nil,
                  let version = entry["version"] as? Int, version > 0 else { return nil }
            // Auto-kept labels (fragments, sticky reviewed translations)
            // have a committed label but no review row: reviewId and kind
            // are both null. Anything else must carry a valid review id
            // and kind; a half-present review is rejected, never assumed.
            let review = entry["reviewId"], kind = entry["kind"]
            let reviewMissing = review == nil || review is NSNull
            let kindMissing = kind == nil || kind is NSNull
            if reviewMissing && kindMissing { continue }
            guard let review = review as? String, UUID(uuidString: review) != nil,
                  let kind = kind as? String, ["missing", "review"].contains(kind) else { return nil }
        }
        return entries
    }
    static func validOnline(_ value: [String: String]?, bundleID: String, revision: String, now: Date = Date()) -> [String: String]? {
        guard let value, revision.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              value["bundleId"] == bundleID, value["revision"] == revision,
              let token = value["token"], token.range(of: "^mrt1\\.[0-9a-f]{64}$", options: .regularExpression) != nil,
              let raw = value["endpoint"], let url = URL(string: raw), url.scheme == "https", url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, DiscoveryURLPolicy.isSafe(url),
              let expiry = value["expiresAt"],
              let activation = value["activation"], activation.count <= 4096,
              activation.split(separator: ".", omittingEmptySubsequences: false).count == 3,
              activation.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty }),
              let installation = value["installationId"], !installation.isEmpty, installation.count <= 128 else { return nil }
        let formatter = ISO8601DateFormatter()
        var date = formatter.date(from: expiry)
        if date == nil { formatter.formatOptions.insert(.withFractionalSeconds); date = formatter.date(from: expiry) }
        guard let date, date > now, date.timeIntervalSince(now) <= 90 * 86_400 else { return nil }
        return value
    }
}

/// Rejects redirects even to the same host. Streams and caps response bytes before JSON parsing.
final class RuntimeTranslationHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    #if DEBUG
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        // Numeric/boolean connection milestones only, never URLs, headers or credentials.
        let values = metrics.transactionMetrics
        print("RuntimeTranslationHTTP metrics transactions=\(values.count) duration=\(metrics.taskInterval.duration) dns=\(values.contains { $0.domainLookupEndDate != nil }) connected=\(values.contains { $0.connectEndDate != nil }) sent=\(values.contains { $0.requestEndDate != nil }) response=\(values.contains { $0.responseStartDate != nil })")
    }
    #endif
    func post(_ endpoint: URL, token: String, activation: String? = nil, object: [String: Any],
              configuration: URLSessionConfiguration = .ephemeral) async throws -> [String: Any] {
        // Issuance may wait for mobile TLS/auth and staging database recovery.
        // Only issuance retries, never dictionary mutations or arbitrary HTTP failures.
        let isIssue = object["action"] as? String == "issue"
        let attempts = isIssue ? 2 : 1
        for attempt in 0..<attempts {
            try Task.checkCancellation()
            do {
                return try await postOnce(endpoint, token: token, activation: activation,
                    object: object, configuration: configuration, isIssue: isIssue)
            } catch let error as URLError {
                guard isIssue, attempt + 1 < attempts,
                      [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(error.code) else { throw error }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        throw RuntimeTranslationError.network
    }

    private func postOnce(_ endpoint: URL, token: String, activation: String?, object: [String: Any],
                          configuration: URLSessionConfiguration, isIssue: Bool) async throws -> [String: Any] {
        configuration.timeoutIntervalForRequest = isIssue ? 60 : 30
        configuration.timeoutIntervalForResource = isIssue ? 65 : 35
        configuration.httpCookieStorage = nil; configuration.urlCache = nil; configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let body = try JSONSerialization.data(withJSONObject: object)
        guard body.count <= 48 * 1024 else { throw RuntimeTranslationError.invalid }
        var request = URLRequest(url: endpoint, timeoutInterval: isIssue ? 60 : 30)
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("MirsaRuntimeTranslation/1.0", forHTTPHeaderField: "User-Agent")
        // Public build metadata only; never install/account IDs or cached errors.
        for (key, header) in [("CFBundleShortVersionString", "X-Mirsa-App-Version"),
                              ("CFBundleVersion", "X-Mirsa-App-Build")] {
            if let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
               value.range(of: "^[0-9A-Za-z.]{1,32}$", options: .regularExpression) != nil {
                request.setValue(value, forHTTPHeaderField: header)
            }
        }
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let activation { request.setValue(activation, forHTTPHeaderField: "X-Mirsa-Activation") }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do { (bytes, response) = try await session.bytes(for: request) }
        catch {
            #if DEBUG
            // Allowlisted diagnostics only. Never log endpoint, headers, body or error userInfo.
            let code = (error as NSError).code
            let phase = ["issue", "dictionary", "refresh"].contains(object["action"] as? String ?? "")
                ? (object["action"] as? String ?? "unknown") : "unknown"
            print("RuntimeTranslationHTTP transport phase=\(phase) code=\(code) main=\(Thread.isMainThread)")
            #endif
            throw error
        }
        guard let response = response as? HTTPURLResponse else { throw RuntimeTranslationError.network }
        // Status is safe to diagnose; never include response bodies, URLs or credentials in errors.
        guard response.statusCode == 200 else { throw RuntimeTranslationError.httpStatus(response.statusCode) }
        // Full canonical refreshes include runtime-learned labels, not just a
        // scanner batch. Match the server's bounded 8 MiB refresh contract.
        // A dictionary reply carries the batch's translations plus its queue
        // receipts and canonical entries (three copies of the batch's text),
        // so a 128-item group of long labels exceeds 48 KiB: the dictionary
        // action gets the server's matching 256 KiB bound. All other
        // response types keep the smaller 48 KiB limit.
        let action = object["action"] as? String
        let responseLimit = action == "refresh" ? 8 * 1_048_576 : action == "dictionary" ? 256 * 1024 : 48 * 1024
        guard response.expectedContentLength <= Int64(responseLimit) else { throw RuntimeTranslationError.invalid }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            guard data.count <= responseLimit else { throw RuntimeTranslationError.invalid }
        }
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw RuntimeTranslationError.invalid }
        return result
    }
}
