import Foundation
import CryptoKit

/// Signing-time choices only. This does not promise a remote or runtime disable switch.
enum SigningAddons {
    private struct Module {
        let name: String
        let folder: String
        let digest: String?
    }
    private static func modules(_ options: PersonalProjectOptions) -> [Module] {
        var result: [Module] = []
        if options.appLock { result.append(Module(name: "MirsaAppLock", folder: "AddonAssets", digest: nil)) }
        if options.longShot { result.append(Module(name: "MirsaLongShot", folder: "AddonAssets", digest: nil)) }
        if options.keyboardBar { result.append(Module(name: "MirsaKeyboardBar", folder: "AddonAssets", digest: nil)) }
        if options.listMotion { result.append(Module(name: "MirsaListMotion", folder: "AddonAssets", digest: nil)) }
        if options.adBlock { result.append(Module(name: "MirsaAdBlock", folder: "AdBlockAssets", digest: nil)) }
        if options.inspector { result.append(Module(name: "MirsaInspector", folder: "InspectorAssets", digest: "4a257e6cb32d841905c6b96a323bea4eef9ec85892b310bd863fd0397697b751")) }
        return result
    }
    static func needsPackedProof(_ options: PersonalProjectOptions) -> Bool {
        !modules(options).filter { !options.hasExplicitAddon(named: $0.name + ".dylib") }.isEmpty
    }
    private static var failure: Error { SideloadError.message(SigningAddonsText.failure) }
    private static func rejected(_ module: Module, _ reason: String) -> Error {
        guard module.name == "MirsaInspector" else { return failure }
        let detail = "addon=MirsaInspector " + reason
        RuntimeOriginalIPA.diagnosticLine(detail)
        return SideloadError.message(SigningAddonsText.failure + "\n" + detail)
    }
    private static func regular(_ url: URL, module: Module) throws {
        let values: URLResourceValues
        if module.name == "MirsaInspector" {
            values = try RuntimeOriginalIPA.diagnosticParse(stage: "collector-resource-metadata", file: module.name + ".dylib") {
                try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            }
        } else { values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) }
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= 4 * 1024 * 1024 else { throw rejected(module, "reason=not-regular-or-symlink-or-size-limit") }
    }
    private static func executable(_ info: [String: Any]) throws -> String {
        guard let value = info["CFBundleExecutable"] as? String,
              !value.isEmpty, value != ".", value != "..",
              !value.contains("/"), !value.contains("\\") else { throw failure }
        return value
    }
    static func apply(app: URL, info: inout [String: Any], options: PersonalProjectOptions) throws {
        let selected = modules(options)
        guard !selected.isEmpty else { return }
        let name = try executable(info)
        let frameworks = app.appendingPathComponent("Frameworks")
        for path in [app, frameworks, app.appendingPathComponent(name)] {
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path.path)) == nil else { throw failure }
        }
        var assets: [URL] = []
        for module in selected {
            guard let asset = Bundle.main.url(forResource: module.name, withExtension: "dylib", subdirectory: module.folder) else { throw rejected(module, "reason=bundled-resource-missing") }
            try regular(asset, module: module)
            if let expected = module.digest {
                let bytes = try RuntimeOriginalIPA.diagnosticParse(stage: "collector-bundled-read", file: module.folder + "/" + module.name + ".dylib") { try Data(contentsOf: asset) }
                let actual = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                if actual != expected {
                    // Re-signing Mirsa can thin/re-sign resource dylibs too. A raw file
                    // digest includes those mutable signature bytes. Pin every code and
                    // load-command byte of the known collector slices instead, not a
                    // writable adjacent manifest. No other add-on uses this fallback.
                    do { try SigningCollectorIntegrity.verify(bytes) }
                    catch {
                        throw rejected(module, "reason=bundled-integrity-mismatch expected=\(expected) actual=\(actual) detail=\(error.localizedDescription)")
                    }
                    RuntimeOriginalIPA.diagnosticLine("addon=MirsaInspector integrity=verified-code signature-or-container-changed expected-file-sha256=\(expected) actual-file-sha256=\(actual)")
                } else {
                    RuntimeOriginalIPA.diagnosticLine("addon=MirsaInspector integrity=verified-original-file sha256=\(actual)")
                }
            }
            let library = module.name + ".dylib"
            if options.hasExplicitAddon(named: library) {
                continue
            }
            let destination = frameworks.appendingPathComponent(library)
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) == nil else {
                throw rejected(module, "reason=destination-already-exists-or-symlink")
            }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDir) {
                guard !isDir.boolValue else { throw rejected(module, "reason=destination-already-exists-or-symlink") }
                guard options.shouldReplaceCollisions else { throw SigningCollisionError(names: [library]) }
            }
            assets.append(asset)
        }
        let language = AppLanguageStore.snapshot.rawValue
        var configurations: [(String, [String: Any])] = []
        if options.appLock {
            configurations.append(("MirsaAppLock.json", ["enabled": true, "graceSeconds": 0, "language": language]))
            info["NSFaceIDUsageDescription"] = SigningAddonsText.faceReason
        }
        if options.longShot {
            configurations.append(("MirsaLongShot.json", ["enabled": true, "language": language]))
            info["NSPhotoLibraryAddUsageDescription"] = SigningAddonsText.photoReason
        }
        if options.keyboardBar { configurations.append(("MirsaKeyboardBar.plist", try KeyboardBarConfiguration.load().seed(language: language))) }
        if options.listMotion { configurations.append(("MirsaListMotion.plist", ["enabled": true, "style": "slide", "speed": 1.0, "down": false])) }
        for (filename, value) in configurations {
            let destination = app.appendingPathComponent(filename)
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) == nil else { throw failure }
            var cfgIsDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: destination.path, isDirectory: &cfgIsDir) {
                guard !cfgIsDir.boolValue, options.shouldReplaceCollisions else { throw failure }
            }
            let bytes = filename.hasSuffix(".json")
                ? try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
                : try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
            let limit = filename == "MirsaKeyboardBar.plist" ? 256 * 1024 : 4096
            guard bytes.count <= limit else { throw failure }
            try bytes.write(to: destination, options: .atomic)
        }
        if !assets.isEmpty {
            try IPAEditorService.run("inject", input: app, executable: name, libraries: assets, newFirst: false, replaceCollisions: options.shouldReplaceCollisions)
            try verify(app: app, options: options)
        }
    }
    static func verify(app: URL, options: PersonalProjectOptions) throws {
        let selected = modules(options).filter { !options.hasExplicitAddon(named: $0.name + ".dylib") }
        guard !selected.isEmpty else { return }
        let frameworks = app.appendingPathComponent("Frameworks")
        let name = try executable(IPAEditorService.info(in: app))
        for path in [app, frameworks, app.appendingPathComponent(name)] {
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path.path)) == nil else { throw failure }
        }
        let loads = try IPAEditorService.dependencies(of: app.appendingPathComponent(name))
        for module in selected {
            let library = module.name + ".dylib"
            let target = frameworks.appendingPathComponent(library)
            try regular(target, module: module)
            let loadCount = loads.filter({ $0 == "@loader_path/Frameworks/" + library }).count
            guard loadCount == 1 else { throw rejected(module, "reason=dependency-count actual=\(loadCount) expected=1") }
            do { try IPAEditorService.run("validate", input: target) }
            catch { throw rejected(module, "reason=injected-library-invalid detail=\(error.localizedDescription)") }
        }
    }
    static func verifyPacked(_ ipa: URL, options: PersonalProjectOptions) throws {
        guard !modules(options).filter({ !options.hasExplicitAddon(named: $0.name + ".dylib") }).isEmpty else { return }
        let stage = try MirsaManagedTmp.begin("signing-addons-proof")
        defer { MirsaManagedTmp.end(stage) }
        let archive = stage.appendingPathComponent("archive")
        try IPAEditorService.run("extract", input: ipa, output: archive)
        try verify(app: IPAEditorService.app(in: archive), options: options)
    }
}


/// Fixed-layout integrity pins for the existing, unchanged bundled collector only.
/// This is NOT a general Mach-O parser. Unknown layouts/architectures fail closed.
/// A signer may replace the trailing signature and resize __LINKEDIT, or thin FAT.
/// Every other byte (including all load commands, imports and signature offset)
/// remains covered by the compiled-in SHA-256 pins. No dylib is loaded or executed.
enum SigningCollectorIntegrity {
    private static func invalid(_ reason: String) -> Error {
        NSError(domain: "MirsaCollectorIntegrity", code: 42, userInfo: [NSLocalizedDescriptionKey: reason])
    }
    private static func word(_ data: Data, _ offset: Int, big: Bool = false) throws -> UInt32 {
        guard offset >= 0, offset <= data.count - 4 else { throw invalid("truncated-word") }
        let bytes = data[offset..<offset + 4]
        return big ? bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            : bytes.reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
    private static func wide(_ data: Data, _ offset: Int) throws -> UInt64 {
        UInt64(try word(data, offset)) | (UInt64(try word(data, offset + 4)) << 32)
    }
    static func verify(_ data: Data) throws {
        guard data.count >= 32, data.count <= 4 * 1024 * 1024 else { throw invalid("file-size") }
        if try word(data, 0, big: true) != 0xcafebabe {
            try slice(data)
            return
        }
        let count = Int(try word(data, 4, big: true))
        guard (1...2).contains(count), data.count >= 8 + 20 * count else { throw invalid("fat-architecture-count") }
        var ranges: [Range<Int>] = [], subtypes = Set<UInt32>()
        for index in 0..<count {
            let at = 8 + 20 * index
            let cpu = try word(data, at, big: true), subtype = try word(data, at + 4, big: true)
            let offset = Int(try word(data, at + 8, big: true)), size = Int(try word(data, at + 12, big: true))
            let alignment = try word(data, at + 16, big: true)
            guard alignment <= 14, offset % (1 << Int(alignment)) == 0 else { throw invalid("fat-alignment") }
            guard cpu == 0x0100000c, subtypes.insert(subtype).inserted,
                  offset >= 8 + 20 * count, size >= 32, offset <= data.count,
                  size <= data.count - offset else { throw invalid("fat-slice-bounds-or-architecture") }
            let range = offset..<offset + size
            guard !ranges.contains(where: { $0.overlaps(range) }) else { throw invalid("fat-overlapping-slices") }
            ranges.append(range)
            let bytes = Data(data[range])
            guard try word(bytes, 4) == cpu, try word(bytes, 8) == subtype else { throw invalid("fat-header-slice-mismatch") }
            try slice(bytes)
        }
        // Only zero alignment padding is permitted outside the verified slices.
        var cursor = 8 + 20 * count
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard data[cursor..<range.lowerBound].allSatisfy({ $0 == 0 }) else { throw invalid("fat-nonzero-padding") }
            cursor = range.upperBound
        }
        guard data[cursor..<data.count].allSatisfy({ $0 == 0 }) else { throw invalid("fat-nonzero-trailing-bytes") }
    }
    private static func slice(_ data: Data) throws {
        guard data.count > 32, try word(data, 0) == 0xfeedfacf,
              try word(data, 4) == 0x0100000c else { throw invalid("unsupported-or-truncated-slice") }
        let sigOffset: Int, link: Int, signature: Int, expected: String
        switch try word(data, 8) {
        case 0:
            sigOffset = 98832; link = 2568; signature = 3808
            expected = "5a2de650290b3d5d85d27869f2846b2177fc5b3407e259508321c704fd08f9e5"
        default: throw invalid("unsupported-cpu-subtype")
        }
        guard data.count > sigOffset else { throw invalid("unsupported-or-truncated-slice") }
        // Pin the signature start, and validate the ONLY three normalized fields.
        // __LINKEDIT must still end at EOF; VM capacity is bounded to 16 KiB pages.
        let signatureBytes = UInt64(try word(data, signature + 12))
        let fileSize = try wide(data, link + 48), vmSize = try wide(data, link + 32)
        guard signatureBytes >= 12, signatureBytes == UInt64(data.count - sigOffset),
              fileSize == UInt64(data.count - 81920) else { throw invalid("signature-or-linkedit-range") }
        let maximumVM = ((max(fileSize, 35984) + 16383) / 16384) * 16384
        guard vmSize >= fileSize,
              vmSize % 4096 == 0, vmSize <= maximumVM else { throw invalid("signature-or-linkedit-range") }
        let envelopeSize = UInt64(try word(data, sigOffset + 4, big: true))
        guard try word(data, sigOffset, big: true) == 0xfade0cc0,
              envelopeSize >= 12, envelopeSize <= signatureBytes else { throw invalid("signature-envelope") }
        let slots = UInt64(try word(data, sigOffset + 8, big: true))
        guard slots <= (envelopeSize - 12) / 8 else { throw invalid("signature-slot-count") }
        for slot in 0..<Int(slots) {
            let offset = UInt64(try word(data, sigOffset + 16 + slot * 8, big: true))
            guard offset >= 12 + slots * 8, offset <= envelopeSize - 8 else { throw invalid("signature-slot-offset") }
            let size = UInt64(try word(data, sigOffset + Int(offset) + 4, big: true))
            guard size >= 8, size <= envelopeSize - offset else { throw invalid("signature-slot-size") }
        }
        var code = Data(data.prefix(sigOffset))
        for (offset, size) in [(link + 32, 8), (link + 48, 8), (signature + 12, 4)] {
            code.replaceSubrange(offset..<offset + size, with: repeatElement(UInt8(0), count: size))
        }
        let actual = SHA256.hash(data: code).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw invalid("code-or-load-command-sha256-mismatch expected=\(expected) actual=\(actual)") }
    }
}

enum SigningAddonsText {
    private static func pick(_ en: String, _ ar: String, _ de: String, _ kmr: String, _ ckb: String) -> String {
        switch AppLanguageStore.snapshot {
        case .english: return en
        case .arabic: return ar
        case .german: return de
        case .kurmanji: return kmr
        case .sorani: return ckb
        }
    }
    static var appLock: String { pick("App lock", "قفل التطبيق", "App-Sperre", "Kilîta sepanê", "قفڵی ئەپ") }
    static var longShot: String { pick("Long screenshot", "لقطة شاشة طويلة", "Langer Screenshot", "Dîmena dirêj", "وێنەی شاشەی درێژ") }
    static var keyboardBar: String { pick("Keyboard tools and emoji", "أدوات الكيبورد والإيموجي", "Tastaturwerkzeuge und Emoji", "Amûrên klavyeyê û emoji", "ئامراز و ئیمۆجی تەختەکلیل") }
    static var listMotion: String { pick("List animations", "حركات القوائم", "Listenanimationen", "Tevgerên lîsteyan", "جوڵەی لیستەکان") }
    static var faceReason: String { pick("Unlock this app with Face ID or your device passcode.", "افتح التطبيق باستخدام Face ID أو رمز مرور الجهاز.", "Entsperre die App mit Face ID oder deinem Gerätecode.", "Sepanê bi Face ID an pêborîna cîhazê veke.", "ئەپەکە بە Face ID یان کۆدی ئامێرەکەت بکەرەوە.") }
    static var photoReason: String { pick("Used to save the long screenshot you capture.", "يُستخدم لحفظ لقطة الشاشة الطويلة التي تلتقطها.", "Wird verwendet, um den aufgenommenen langen Screenshot zu sichern.", "Ji bo tomarkirina dîmena dirêj a ku te girtiye tê bikaranîn.", "بۆ پاشەکەوتکردنی وێنەی شاشەی درێژی گیراوەکەت بەکاردێت.") }
    static var adBlock: String { pick("Block ads", "حجب الإعلانات", "Werbung blockieren", "Astengkirina reklaman", "بلۆککردنی ڕیکلام") }
    static var inspector: String { pick("Class collector (Arabic interface)", "جامع الكلاسات (واجهة عربية)", "Klassen-Sammler (arabische Oberfläche)", "Komkerê classan (rûyê erebî)", "کۆکەرەوەی کلاسەکان (ڕووکارێکی عەرەبی)") }
    static var resign: String { pick("Changes require signing and reinstalling the app. Its retained original stays unchanged.", "أي تغيير بده إعادة توقيع وتثبيت التطبيق. النسخة الأصلية المحفوظة ما بتتغيّر.", "Änderungen erfordern erneutes Signieren und Installieren. Das gespeicherte Original bleibt unverändert.", "Guhertin îmzekirin û sazkirina nû dixwazin. Orîjînala tomarkirî nayê guhertin.", "گۆڕانکاری پێویستی بە واژۆکردن و دامەزراندنەوەی ئەپەکە هەیە. ڕەسەنی هەڵگیراو ناگۆڕێت.") }
    static var adScope: String { pick("Known ad domains in supported URLSession requests only. Not web views, sockets or every ad.", "دومينات إعلانات معروفة بطلبات URLSession المدعومة بس. مو صفحات الويب أو السوكيت أو كل الإعلانات.", "Nur bekannte Werbedomains in unterstützten URLSession-Anfragen. Keine Webansichten, Sockets oder vollständige Werbesperre.", "Tenê domainên reklamên naskirî di daxwazên URLSession ên piştgirîkirî de. Ne webview, socket an hemû reklam.", "تەنها دۆمەینی ڕیکلامی ناسراو لە داواکارییە پشتگیریکراوەکانی URLSession. نە پەڕەی وێب یان سۆکێت یان هەموو ڕیکلامێک.") }
    static var failure: String { pick("The selected add-on could not be verified. Signing stopped.", "ما قدرنا نتحقق من الإضافة المختارة. وقف التوقيع.", "Die gewählte Erweiterung konnte nicht geprüft werden. Signieren gestoppt.", "Pêveka hilbijartî nehat piştrastkirin. Îmzekirin sekinî.", "زیادکراوی هەڵبژێردراو پشتڕاست نەکرایەوە. واژۆکردن وەستا.") }
}
