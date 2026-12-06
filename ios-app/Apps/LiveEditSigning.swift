import Foundation

/// Uses the existing native injection and signing path on the disposable extracted app.
/// No remote service, entitlement expansion or change to the retained original IPA.
enum LiveEditSigning {
    static let library = "MirsaLiveEdit.dylib"
    static let configuration = "MirsaLiveEdit.plist"
    static var bundledLibrary: URL? {
        Bundle.main.url(forResource: "MirsaLiveEdit", withExtension: "dylib", subdirectory: "LiveEditAssets")
    }
    static var language: String {
        switch AppLanguageStore.snapshot {
        case .english: return "en"
        case .arabic: return "ar"
        case .german: return "de"
        case .kurmanji: return "kmr"
        case .sorani: return "ckb"
        }
    }
    private static var failure: Error { SideloadError.message(LiveEditText.text("missingLibrary")) }
    private static func regular(_ url: URL, limit: Int) throws {
        let a = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard a.isRegularFile == true, a.isSymbolicLink != true, let size = a.fileSize,
              size > 0, size <= limit else { throw failure }
    }
    static func apply(app: URL, info: inout [String: Any], enabled: Bool) throws {
        guard enabled else { return }
        guard let asset = bundledLibrary,
              let executable = info["CFBundleExecutable"] as? String,
              !executable.isEmpty, executable != ".", executable != "..",
              !executable.contains("/"), !executable.contains("\\") else { throw failure }
        try regular(asset, limit: 4 * 1024 * 1024)
        let fm = FileManager.default
        let framework = app.appendingPathComponent("Frameworks")
        for path in [app, framework, app.appendingPathComponent(configuration), framework.appendingPathComponent(library), app.appendingPathComponent(executable)] {
            guard (try? fm.destinationOfSymbolicLink(atPath: path.path)) == nil else { throw failure }
        }
        guard !fm.fileExists(atPath: framework.appendingPathComponent(library).path),
              !fm.fileExists(atPath: app.appendingPathComponent(configuration).path) else { throw failure }
        try IPAEditorService.run("inject", input: app, executable: executable, libraries: [asset], newFirst: false)
        let config: [String: Any] = ["schema": 1, "language": language, "enabled": true]
        try PropertyListSerialization.data(fromPropertyList: config, format: .binary, options: 0)
            .write(to: app.appendingPathComponent(configuration), options: [.atomic, .completeFileProtection])
        if (info["NSFaceIDUsageDescription"] as? String)?.isEmpty != false {
            info["NSFaceIDUsageDescription"] = LiveEditText.text("authenticate")
        }
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"), options: .atomic)
        try verify(app: app)
    }
    static func verify(app: URL) throws {
        do {
            let fm = FileManager.default
            let dylib = app.appendingPathComponent("Frameworks").appendingPathComponent(library)
            let config = app.appendingPathComponent(configuration)
            let infoURL = app.appendingPathComponent("Info.plist")
            for u in [app, app.appendingPathComponent("Frameworks"), dylib, config, infoURL] {
                guard (try? fm.destinationOfSymbolicLink(atPath: u.path)) == nil else { throw failure }
            }
            try regular(dylib, limit: 4 * 1024 * 1024)
            try regular(config, limit: 8192)
            let actual = try PropertyListSerialization.propertyList(from: Data(contentsOf: config), format: nil) as? [String: Any]
            guard actual?["schema"] as? Int == 1, actual?["enabled"] as? Bool == true,
                  let lang = actual?["language"] as? String, ["en", "ar", "de", "kmr", "ckb"].contains(lang), actual?.count == 3 else { throw failure }
            let info = try IPAEditorService.info(in: app)
            guard let executable = info["CFBundleExecutable"] as? String,
                  !executable.isEmpty, executable != ".", executable != "..",
                  !executable.contains("/"), !executable.contains("\\"),
                  (try? fm.destinationOfSymbolicLink(atPath: app.appendingPathComponent(executable).path)) == nil else { throw failure }
            let loads = try IPAEditorService.dependencies(of: app.appendingPathComponent(executable))
            guard loads.filter({ $0 == "@loader_path/Frameworks/" + library }).count == 1 else { throw failure }
            try IPAEditorService.run("validate", input: dylib)
        } catch { throw failure }
    }
    /// Called for the final archive too, including configuration-only exports.
    static func verifyPacked(_ ipa: URL) throws {
        let stage = try MirsaManagedTmp.begin("live-edit-proof")
        defer { MirsaManagedTmp.end(stage) }
        let archive = stage.appendingPathComponent("archive")
        try IPAEditorService.run("extract", input: ipa, output: archive)
        try verify(app: IPAEditorService.app(in: archive))
    }
}
