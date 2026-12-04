import Foundation
import CoreFoundation

/// Independent package-only normalization. No access acquisition or system writes.
enum MirsaPosterNormalize {
    static let rawName = "com.apple.posterkit.provider.descriptor.identifier"
    static let userInfoName = "com.apple.posterkit.provider.contents.userInfo"

    static func shouldNormalize(source: URL, packageRoot: URL) throws -> Bool {
        let root = packageRoot.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let path = source.resolvingSymlinksInPath().standardizedFileURL.path
        guard path == String(root.dropLast()) || path.hasPrefix(root) else { throw PosterBoardStore.failure("Descriptor escaped private extraction root.") }
        return !path.dropFirst(root.count).split(separator: "/").contains { $0.lowercased() == "container" }
    }

    /// Coherent linked packages retain ALL bytes. Numeric-only templates retain the legacy three-field normalization.
    static func normalize(source: URL, packageRoot: URL, identifier: Int) throws -> Set<String> {
        guard try shouldNormalize(source: source, packageRoot: packageRoot) else { return [] }
        guard (10_000...99_999).contains(identifier) else { throw PosterBoardStore.failure("Numeric test identity out of range.") }
        let fm = FileManager.default
        let raw = try String(contentsOf: source.appendingPathComponent(rawName), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard Int(raw) != nil, raw.count <= 16 else { throw PosterBoardStore.failure("Unsupported numeric wallpaper identity.") }
        let before = try PosterBoardStore.manifest(source)
        if before.keys.contains(where: { $0.hasSuffix(Self.suggestionName) }) {
            try validateCoherence(source: source)
            return []
        }
        let fields = [
            (rawName, ""),
            (userInfoName, "wallpaperRepresentingIdentifier"),
            ("Wallpaper.plist", "identifier")
        ]
        var updates: [(String, Data)] = []
        for (name, key) in fields {
            let matches = before.keys.filter { $0.split(separator: "/").last.map(String.init) == name }
            guard matches.count == 1, let relative = matches.first else {
                throw PosterBoardStore.failure("Expected one known \(name) in approved package.")
            }
            let url = source.appendingPathComponent(relative)
            let original = try Data(contentsOf: url)
            guard original.count <= 262_144 else { throw PosterBoardStore.failure("Oversized package identity metadata.") }
            let data: Data
            if key.isEmpty {
                guard String(data: original, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
                    throw PosterBoardStore.failure("Approved raw identity differs.")
                }
                data = Data(String(identifier).utf8)
            } else {
                var format = PropertyListSerialization.PropertyListFormat.binary
                guard var object = try PropertyListSerialization.propertyList(from: original, format: &format) as? [String: Any],
                      let old = object[key], String(describing: old) == raw else {
                    throw PosterBoardStore.failure("Approved top-level identity differs in \(name).")
                }
                object[key] = identifier
                data = try PropertyListSerialization.data(fromPropertyList: object, format: format, options: 0)
            }
            updates.append((relative, data))
        }
        for (relative, bytes) in updates {
            let url = source.appendingPathComponent(relative)
            let attributes = try fm.attributesOfItem(atPath: url.path)
            try bytes.write(to: url, options: .atomic)
            // Keep the extracted mode, but leave the atomic rewrite timestamp fresh.
            var retained: [FileAttributeKey: Any] = [:]
            retained[.posixPermissions] = attributes[.posixPermissions]
            try fm.setAttributes(retained, ofItemAtPath: url.path)
        }
        let after = try PosterBoardStore.manifest(source)
        let changed = Set(before.keys.filter { before[$0] != after[$0] })
        guard Set(before.keys) == Set(after.keys), changed == Set(updates.map { $0.0 }) else {
            throw PosterBoardStore.failure("Normalization changed unexpected package files.")
        }
        return changed
    }

    static let suggestionName = "com.apple.posterkit.provider.identifierURL.suggestionMetadata.plist"

    /// Read-only validation, also used before skipping an exact owned copy.
    /// Never unarchive classes or infer gallery registration from files.
    static func validateCoherence(source: URL) throws {
        let files = try PosterBoardStore.manifest(source)
        func one(_ name: String) throws -> URL {
            let matches = files.keys.filter { $0.split(separator: "/").last.map(String.init) == name }
            guard matches.count == 1, let relative = matches.first else {
                throw PosterBoardStore.failure("Ambiguous wallpaper identity metadata; exact installation needs repair.")
            }
            return source.appendingPathComponent(relative)
        }
        func bytes(_ url: URL) throws -> Data {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= 262_144 else { throw PosterBoardStore.failure("Oversized wallpaper identity metadata.") }
            let data = try Data(contentsOf: url)
            guard data.count <= 262_144 else { throw PosterBoardStore.failure("Oversized wallpaper identity metadata.") }
            return data
        }
        func plist(_ url: URL) throws -> [String: Any] {
            guard let value = try PropertyListSerialization.propertyList(from: bytes(url), format: nil) as? [String: Any] else {
                throw PosterBoardStore.failure("Invalid wallpaper identity metadata.")
            }
            return value
        }
        let rawData = try bytes(one(rawName))
        guard let raw = String(data: rawData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count <= 16, !raw.isEmpty, raw.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), Int(raw) != nil else {
            throw PosterBoardStore.failure("Invalid wallpaper raw identity.")
        }
        let info = try plist(one(userInfoName)), wallpaperURL = try one("Wallpaper.plist")
        let wallpaper = try plist(wallpaperURL)
        guard let infoID = info["wallpaperRepresentingIdentifier"], String(describing: infoID) == raw,
              let wallID = wallpaper["identifier"], String(describing: wallID) == raw else {
            throw PosterBoardStore.failure("Wallpaper identities disagree; exact installation needs repair.")
        }
        let suggestions = files.keys.filter { $0.split(separator: "/").last.map(String.init) == suggestionName }
        guard !suggestions.isEmpty else { return } // Numeric-only template policy is unchanged.
        guard suggestions.count == 1, let suggestion = suggestions.first,
              info["wallpaperRepresentingFileName"] as? String == wallpaperURL.deletingLastPathComponent().lastPathComponent,
              let filename = info["wallpaperRepresentingFileName"] as? String, filename.hasPrefix(raw + ".") else {
            throw PosterBoardStore.failure("Linked wallpaper filename disagrees; exact installation needs repair.")
        }
        // XML property-list conversion exposes UID references as CF$UID dictionaries.
        // This is serialization only, never NSKeyedUnarchiver or custom-class decoding.
        let archive = try plist(source.appendingPathComponent(suggestion))
        let xml = try PropertyListSerialization.data(fromPropertyList: archive, format: .xml, options: 0)
        // A direct XML reparse reconstitutes opaque UIDs. Rename only the serialized
        // UID key first so public plist parsing keeps ordinary bounded dictionaries.
        let readable = Data(String(decoding: xml, as: UTF8.self)
            .replacingOccurrences(of: "<key>CF$UID</key>", with: "<key>MirsaUIDIndex</key>").utf8)
        guard readable.count <= 2_097_152,
              let expanded = try PropertyListSerialization.propertyList(from: readable, format: nil) as? [String: Any],
              expanded["$archiver"] as? String == "NSKeyedArchiver",
              let objects = expanded["$objects"] as? [Any], objects.count <= 128,
              let top = expanded["$top"] as? [String: Any], top.count == 1 else {
            throw PosterBoardStore.failure("Unsupported linked wallpaper metadata; nothing rewritten.")
        }
        func resolve(_ ref: Any?) throws -> Any {
            guard let uid = ref as? [String: Any], uid.count == 1,
                  let number = uid["MirsaUIDIndex"] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue == Double(number.intValue),
                  objects.indices.contains(number.intValue) else {
                throw PosterBoardStore.failure("Invalid linked wallpaper reference.")
            }
            return objects[number.intValue]
        }
        guard let root = try resolve(top["root"]) as? [String: Any],
              let item = try resolve(root["suggestedGalleryItem"]) as? [String: Any],
              try resolve(item["descriptorIdentifier"]) as? String == raw + ".DYNAMIC",
              let provider = try resolve(item["extensionBundleIdentifier"]) as? String,
              ["com.apple.WallpaperKit.CollectionsPoster", "com.apple.Posters.CollectionsPosterApp"].contains(provider),
              let assets = wallpaper["assets"] as? [String: Any] else {
            throw PosterBoardStore.failure("Linked wallpaper descriptor disagrees; exact installation needs repair.")
        }
        var identifiers = 0
        func validateAssets(_ value: Any, depth: Int) throws {
            guard depth <= 12 else { throw PosterBoardStore.failure("Wallpaper asset metadata is too deep.") }
            if let dictionary = value as? [String: Any] {
                for (key, child) in dictionary {
                    if key == "identifier" {
                        guard String(describing: child) == raw else {
                            throw PosterBoardStore.failure("Linked wallpaper asset identity disagrees; exact installation needs repair.")
                        }
                        identifiers += 1
                    } else { try validateAssets(child, depth: depth + 1) }
                }
            } else if let array = value as? [Any] {
                for child in array { try validateAssets(child, depth: depth + 1) }
            }
        }
        try validateAssets(assets, depth: 0)
        guard identifiers > 0 else { throw PosterBoardStore.failure("Linked wallpaper has no coherent asset identity.") }
    }

}
