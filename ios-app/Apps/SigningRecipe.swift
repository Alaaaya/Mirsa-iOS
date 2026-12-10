import Foundation

/// Portable, deliberately allowlisted settings. Never encodes a project draft or identity vault.
struct SigningRecipe: Codable, Equatable, Sendable {
    static let maximumBytes = 32 * 1024
    static let maximumAddons = 8
    var schema = "mirsa.signing-recipe.v1"
    var sourceIPAURL: String
    var addonURLs: [String]
    var options: Options

    struct Options: Codable, Equatable, Sendable {
        var name: String
        var bundleID: String
        var version: String
        var minimumOS: String
        var outputFilename: String
        var exportExtension: String
        var gameMode: String
        var flags: [String: Bool]
    }
    static let supportedFlags: Set<String> = [
        "fileSharing", "removeURLSchemes", "removeEmbeddedProfile", "removeWatchApp", "removeExtensions",
        "removeAppClips", "translateArabic", "appLock", "longShot", "keyboardBar", "listMotion", "adBlock",
        "inspector", "liveEdit", "backgroundNotifications", "backgroundAudio", "backgroundLocation",
        "linkedDeviceNotifications", "strictProfile", "fixDarkIcon", "fixWhiteIcon", "newTweaksFirst",
        "directInjection", "executablePreflight", "signTestCopy"
    ]

    func validated() throws -> Self {
        guard schema == "mirsa.signing-recipe.v1", addonURLs.count <= Self.maximumAddons,
              Set(addonURLs).count == addonURLs.count,
              Set(options.flags.keys) == Self.supportedFlags,
              ["ipa", "tipa"].contains(options.exportExtension), ["keep", "on", "off"].contains(options.gameMode),
              options.bundleID.isEmpty || (options.bundleID.utf8.count <= 255 && options.bundleID.range(
                of: #"^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$"#, options: .regularExpression) != nil),
              options.name.utf8.count <= 256, options.version.utf8.count <= 32, options.minimumOS.utf8.count <= 32,
              options.outputFilename.utf8.count <= 128, !options.outputFilename.isEmpty,
              !options.outputFilename.contains("/"), !options.outputFilename.contains("\\"),
              options.outputFilename != ".", options.outputFilename != "..",
              [options.name, options.version, options.minimumOS, options.outputFilename].allSatisfy({
                  $0.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
              }),
              options.minimumOS.isEmpty || options.minimumOS.range(of: #"^[0-9]{1,2}(\.[0-9]{1,2}){0,2}$"#, options: .regularExpression) != nil,
              !(options.flags["signTestCopy"] == true && options.flags["linkedDeviceNotifications"] == true) else { throw Failure.invalid }
        _ = try Self.publicURL(sourceIPAURL, extensions: ["ipa"])
        for url in addonURLs { _ = try Self.publicURL(url, extensions: ["dylib", "deb", "zip"]) }
        return self
    }

    /// Shareable URLs must not carry credentials, signed query strings, fragments or LAN/literal hosts.
    static func publicURL(_ raw: String, extensions: Set<String>) throws -> URL {
        guard raw.utf8.count <= 2048,
              !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }), let c = URLComponents(string: raw), let url = c.url,
              c.scheme == "https", c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.port == nil || c.port == 443, let host = c.host?.lowercased(),
              host.utf8.count <= 253, host.contains("."), !host.hasSuffix("."),
              !host.contains(":"), !host.contains("["), !host.contains("]"),
              !["localhost", "local", "internal", "lan", "home", "test", "invalid", "onion", "arpa"].contains(host.split(separator: ".").last.map(String.init) ?? ""),
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                  !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
                  label.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }
              }),
              host.split(separator: ".").last?.contains(where: { $0.isLetter }) == true,
              extensions.contains(url.pathExtension.lowercased()) else { throw Failure.unsafeURL }
        return url
    }

    func encoded() throws -> Data {
        _ = try validated()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumBytes else { throw Failure.invalid }
        return data
    }
    static func decode(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= maximumBytes,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["schema", "sourceIPAURL", "addonURLs", "options"],
              let options = object["options"] as? [String: Any],
              Set(options.keys) == ["name", "bundleID", "version", "minimumOS", "outputFilename", "exportExtension", "gameMode", "flags"] else { throw Failure.invalid }
        return try JSONDecoder().decode(Self.self, from: data).validated()
    }
    func shareLink() throws -> URL {
        let base64 = try encoded().base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        guard let url = URL(string: "mirsa://recipe#" + base64) else { throw Failure.invalid }
        return url
    }
    static func decodeLink(_ text: String) throws -> Self {
        guard text.utf8.count <= maximumBytes * 2, let c = URLComponents(string: text),
              c.scheme == "mirsa", c.host == "recipe", c.path.isEmpty, c.query == nil,
              c.user == nil, c.password == nil, c.port == nil, var fragment = c.fragment,
              fragment.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { throw Failure.invalid }
        fragment = fragment.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        fragment += String(repeating: "=", count: (4 - fragment.count % 4) % 4)
        guard let data = Data(base64Encoded: fragment) else { throw Failure.invalid }
        return try decode(data)
    }
    enum Failure: LocalizedError {
        case invalid, unsafeURL, unsupportedOptions
        var errorDescription: String? {
            switch self {
            case .invalid: return "وصفة توقيع غير صالحة أو أكبر من الحد المسموح."
            case .unsafeURL: return "استخدم روابط https عامة ومباشرة بدون كلمات سر أو رموز دخول أو معاملات رابط."
            case .unsupportedOptions: return "هالمشروع فيه ملفات أو تعديلات محلية ما بتنحفظ بوصفة روابط. صدّر مشروع احتياطي كامل بدل الوصفة."
            }
        }
    }
}
