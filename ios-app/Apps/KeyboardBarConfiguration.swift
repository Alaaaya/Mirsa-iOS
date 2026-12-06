import Foundation
import CryptoKit

/// Signing-time snapshot only. Never adds entitlements or claims cross-app live updates.
struct KeyboardBarConfiguration: Codable, Equatable {
    struct Snippet: Codable, Equatable, Identifiable {
        var id = UUID().uuidString
        var label: String
        var value: String
    }
    var mode = "both"
    var layout = "double"
    var displayStyle = "icons"
    var colorMode = "automatic"
    var customColor: [Double] = [0.16, 0.11, 0.29]
    var emojiEnabled = true
    var autoRecent = true
    var haptics = false
    var allowEngines = false
    var toolOrder = Self.tools
    var enabledTools = Self.tools
    var chosen = ["😀", "😂", "❤️", "👍"]
    var snippets: [Snippet] = []
    var includeSnippets = false
    static let tools = ["selectAll", "cut", "copy", "paste", "undo", "redo", "left", "right", "start", "end", "snippets"]

    init() {}
    private enum CodingKeys: String, CodingKey {
        case mode, layout, displayStyle, colorMode, customColor, emojiEnabled, autoRecent, haptics, allowEngines, toolOrder, enabledTools, chosen, snippets, includeSnippets
    }
    init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = try values.decodeIfPresent(String.self, forKey: .mode) ?? mode
        layout = try values.decodeIfPresent(String.self, forKey: .layout) ?? layout
        displayStyle = try values.decodeIfPresent(String.self, forKey: .displayStyle) ?? displayStyle
        colorMode = try values.decodeIfPresent(String.self, forKey: .colorMode) ?? colorMode
        customColor = try values.decodeIfPresent([Double].self, forKey: .customColor) ?? customColor
        emojiEnabled = try values.decodeIfPresent(Bool.self, forKey: .emojiEnabled) ?? emojiEnabled
        autoRecent = try values.decodeIfPresent(Bool.self, forKey: .autoRecent) ?? autoRecent
        haptics = try values.decodeIfPresent(Bool.self, forKey: .haptics) ?? haptics
        allowEngines = try values.decodeIfPresent(Bool.self, forKey: .allowEngines) ?? allowEngines
        toolOrder = try values.decodeIfPresent([String].self, forKey: .toolOrder) ?? toolOrder
        enabledTools = try values.decodeIfPresent([String].self, forKey: .enabledTools) ?? enabledTools
        chosen = try values.decodeIfPresent([String].self, forKey: .chosen) ?? chosen
        snippets = try values.decodeIfPresent([Snippet].self, forKey: .snippets) ?? snippets
        includeSnippets = try values.decodeIfPresent(Bool.self, forKey: .includeSnippets) ?? includeSnippets
    }

    func validated() -> Self {
        var v = self
        if !["tools", "emoji", "both"].contains(v.mode) { v.mode = "both" }
        if !["single", "double"].contains(v.layout) { v.layout = "double" }
        if !["icons", "text"].contains(v.displayStyle) { v.displayStyle = "icons" }
        if !["automatic", "purple", "adaptive", "custom", "glass"].contains(v.colorMode) { v.colorMode = "automatic" }
        if v.customColor.count != 3 || v.customColor.contains(where: { !$0.isFinite || !(0...1).contains($0) }) {
            v.customColor = [0.16, 0.11, 0.29]
        }
        var order: [String] = []
        for tool in v.toolOrder + Self.tools where Self.tools.contains(tool) && !order.contains(tool) { order.append(tool) }
        v.toolOrder = order
        v.enabledTools = Self.tools.filter { v.enabledTools.contains($0) }
        var emoji: [String] = []
        for item in v.chosen.prefix(512) where item.count == 1 && item.utf16.count <= 128 && !emoji.contains(item) {
            // Runtime performs the authoritative ICU Emoji validation too.
            if item.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 127) }) ||
                item.unicodeScalars.contains(where: { $0.value == 0x20E3 }) { emoji.append(item) }
        }
        v.chosen = emoji
        var ids = Set<String>()
        v.snippets = v.snippets.prefix(20).compactMap { item in
            guard !item.id.isEmpty, item.id.utf16.count <= 80, ids.insert(item.id).inserted else { return nil }
            return Snippet(id: item.id, label: String(item.label.prefix(80)), value: String(item.value.prefix(1024)))
        }
        return v
    }
    func seed(language: String) throws -> [String: Any] {
        let v = validated()
        var result: [String: Any] = ["enabled": true, "language": language, "mode": v.mode, "layout": v.layout,
                "displayStyle": v.displayStyle, "colorMode": v.colorMode, "customColor": v.customColor,
                "emojiEnabled": v.emojiEnabled, "autoRecent": v.autoRecent, "haptics": v.haptics, "allowEngines": v.allowEngines,
                "toolOrder": v.toolOrder, "enabledTools": v.enabledTools, "chosen": v.chosen,
                "snippets": v.includeSnippets ? v.snippets.filter { !$0.label.isEmpty && !$0.value.isEmpty }
                    .map { ["id": $0.id, "label": $0.label, "value": $0.value] } : []]
        // Stable content hash, never a timestamp or per-signing random identifier.
        // Same snapshot preserves app-local changes; a changed snapshot replaces them.
        let canonical = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        result["revision"] = SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
        return result
    }
    private static func file() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("MirsaKeyboardSettings", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var directory = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        return root.appendingPathComponent("settings-v1.json")
    }
    static func load() throws -> Self {
        let url = try file()
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        let data = try Data(contentsOf: url)
        guard data.count <= 256 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        return try JSONDecoder().decode(Self.self, from: data).validated()
    }
    func save() throws {
        let data = try JSONEncoder().encode(validated())
        guard data.count <= 256 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        try data.write(to: Self.file(), options: [.atomic, .completeFileProtection])
    }
}
