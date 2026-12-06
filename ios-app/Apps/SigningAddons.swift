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
        if options.adBlock { result.append(Module(name: "MirsaAdBlock", folder: "AdBlockAssets", digest: nil)) }
        if options.inspector { result.append(Module(name: "MirsaInspector", folder: "InspectorAssets", digest: "051d8415fcdd2f3bff72430c5ab215c996e11b3232aa4aea892a0ed2fc3572ca")) }
        return result
    }
    private static var failure: Error { SideloadError.message(SigningAddonsText.failure) }
    private static func regular(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= 4 * 1024 * 1024 else { throw failure }
    }
    private static func executable(_ info: [String: Any]) throws -> String {
        guard let value = info["CFBundleExecutable"] as? String,
              !value.isEmpty, value != ".", value != "..",
              !value.contains("/"), !value.contains("\\") else { throw failure }
        return value
    }
    static func apply(app: URL, info: [String: Any], options: PersonalProjectOptions) throws {
        let selected = modules(options)
        guard !selected.isEmpty else { return }
        let name = try executable(info)
        let frameworks = app.appendingPathComponent("Frameworks")
        for path in [app, frameworks, app.appendingPathComponent(name)] {
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path.path)) == nil else { throw failure }
        }
        var assets: [URL] = []
        for module in selected {
            guard let asset = Bundle.main.url(forResource: module.name, withExtension: "dylib", subdirectory: module.folder) else { throw failure }
            try regular(asset)
            if let expected = module.digest {
                let actual = SHA256.hash(data: try Data(contentsOf: asset)).map { String(format: "%02x", $0) }.joined()
                guard actual == expected else { throw failure }
            }
            let destination = frameworks.appendingPathComponent(module.name + ".dylib")
            guard !FileManager.default.fileExists(atPath: destination.path),
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) == nil else { throw failure }
            assets.append(asset)
        }
        try IPAEditorService.run("inject", input: app, executable: name, libraries: assets, newFirst: false)
        try verify(app: app, options: options)
    }
    static func verify(app: URL, options: PersonalProjectOptions) throws {
        let selected = modules(options)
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
            try regular(target)
            guard loads.filter({ $0 == "@loader_path/Frameworks/" + library }).count == 1 else { throw failure }
            try IPAEditorService.run("validate", input: target)
        }
    }
    static func verifyPacked(_ ipa: URL, options: PersonalProjectOptions) throws {
        guard !modules(options).isEmpty else { return }
        let stage = try MirsaManagedTmp.begin("signing-addons-proof")
        defer { MirsaManagedTmp.end(stage) }
        let archive = stage.appendingPathComponent("archive")
        try IPAEditorService.run("extract", input: ipa, output: archive)
        try verify(app: IPAEditorService.app(in: archive), options: options)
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
    static var adBlock: String { pick("Block ads", "حجب الإعلانات", "Werbung blockieren", "Astengkirina reklaman", "بلۆککردنی ڕیکلام") }
    static var inspector: String { pick("Class collector (Arabic interface)", "جامع الكلاسات (واجهة عربية)", "Klassen-Sammler (arabische Oberfläche)", "Komkerê classan (rûyê erebî)", "کۆکەرەوەی کلاسەکان (ڕووکارێکی عەرەبی)") }
    static var resign: String { pick("Changes require signing and reinstalling the app. Its retained original stays unchanged.", "أي تغيير بده إعادة توقيع وتثبيت التطبيق. النسخة الأصلية المحفوظة ما بتتغيّر.", "Änderungen erfordern erneutes Signieren und Installieren. Das gespeicherte Original bleibt unverändert.", "Guhertin îmzekirin û sazkirina nû dixwazin. Orîjînala tomarkirî nayê guhertin.", "گۆڕانکاری پێویستی بە واژۆکردن و دامەزراندنەوەی ئەپەکە هەیە. ڕەسەنی هەڵگیراو ناگۆڕێت.") }
    static var adScope: String { pick("Known ad domains in supported URLSession requests only. Not web views, sockets or every ad.", "دومينات إعلانات معروفة بطلبات URLSession المدعومة بس. مو صفحات الويب أو السوكيت أو كل الإعلانات.", "Nur bekannte Werbedomains in unterstützten URLSession-Anfragen. Keine Webansichten, Sockets oder vollständige Werbesperre.", "Tenê domainên reklamên naskirî di daxwazên URLSession ên piştgirîkirî de. Ne webview, socket an hemû reklam.", "تەنها دۆمەینی ڕیکلامی ناسراو لە داواکارییە پشتگیریکراوەکانی URLSession. نە پەڕەی وێب یان سۆکێت یان هەموو ڕیکلامێک.") }
    static var failure: String { pick("The selected add-on could not be verified. Signing stopped.", "ما قدرنا نتحقق من الإضافة المختارة. وقف التوقيع.", "Die gewählte Erweiterung konnte nicht geprüft werden. Signieren gestoppt.", "Pêveka hilbijartî nehat piştrastkirin. Îmzekirin sekinî.", "زیادکراوی هەڵبژێردراو پشتڕاست نەکرایەوە. واژۆکردن وەستا.") }
}
