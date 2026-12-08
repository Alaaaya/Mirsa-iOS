import Foundation

/// Native disk adapter only. The host must hold its exclusive writer lease across
/// snapshot/restore and reload stores after commit. No singleton or actor access.
/// Export roots are curated disposable snapshots; restore roots are real native roots.
enum PortableBackup43NativeSchema {
    typealias Section = PortableBackup43.Section
    enum SchemaError: LocalizedError {
        case invalid(String), unsupportedResources
        var errorDescription: String? {
            switch self {
            case .invalid(let detail): return "Invalid portable native data: " + detail
            case .unsupportedResources:
                return "This project references saved sounds, staged bundle edits or provisioning profiles. These resources are not supported by portable backup yet."
            }
        }
    }
    private static let fm = FileManager.default
    private static let maxRecords = 2_000
    private static let jsonLimit = 4 * 1024 * 1024

    /// Per-operation, never shared mutable global state. Bound the curated copy
    /// itself, not merely the later container export, and consume before writing.
    private final class SnapshotBudget {
        private var bytes = 0
        private var files = 0
        func consume(_ count: Int) throws {
            guard count >= 0, count <= PortableBackup43.maxFile,
                  files < PortableBackup43.maxEntries,
                  count <= PortableBackup43.maxTotal - bytes else { throw PortableBackup43.Failure.limit }
            bytes += count
            files += 1
        }
    }
    private static func writeBytes(_ data: Data, to url: URL, budget: SnapshotBudget?) throws {
        try budget?.consume(data.count)
        try data.write(to: url, options: .atomic)
    }

    /// Three nonoverlapping native roots. Host supplies its own dedicated settings
    /// and general-file roots. Resolving the system container prefix accommodates
    /// Apple's /var alias; every subsequently created component is checked.
    static func trustedRoots() throws -> [Section: URL] {
        try trustedRoots(
            applicationSupport: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
            documents: fm.urls(for: .documentDirectory, in: .userDomainMask)[0])
    }
    static func trustedRoots(applicationSupport: URL, documents: URL) throws -> [Section: URL] {
        let support = PortableBackup43.systemContainerURL(applicationSupport)
        let docs = PortableBackup43.systemContainerURL(documents)
        try ensureDirectory(support); try ensureDirectory(docs)
        let roots: [Section: URL] = [
            .lists: support.appendingPathComponent("MirsaPersonalApps", isDirectory: true),
            .workspaces: docs.appendingPathComponent("Projects", isDirectory: true),
            .staged: support.appendingPathComponent("MirsaTweakLibrary", isDirectory: true)
        ]
        for root in roots.values { try ensureDirectory(root) }
        return roots
    }
    private static func ensureDirectory(_ url: URL) throws {
        guard url.isFileURL, !url.pathComponents.contains("."), !url.pathComponents.contains("..") else {
            throw SchemaError.invalid("root")
        }
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        // Snapshot destinations also arrive via /var; trustedRoots is not the only caller.
        for part in PortableBackup43.systemContainerURL(url).pathComponents.dropFirst() {
            current.appendPathComponent(part, isDirectory: true)
            do {
                let attrs = try fm.attributesOfItem(atPath: current.path)
                guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw SchemaError.invalid("directory link/type") }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                try fm.createDirectory(at: current, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
        }
        try PortableBackup43.checkedRoot(url)
    }
    private static func fileExists(_ url: URL) -> Bool {
        // Includes dangling links; they must be rejected, never silently skipped.
        (try? fm.attributesOfItem(atPath: url.path)) != nil
    }
    private static func read<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T {
        try JSONDecoder().decode(type, from: PortableBackup43.regularData(url, limit: jsonLimit))
    }
    private static func write<T: Encodable>(_ value: T, _ url: URL, budget: SnapshotBudget? = nil) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= jsonLimit else { throw SchemaError.invalid("JSON limit") }
        try writeBytes(data, to: url, budget: budget)
    }
    private static func text(_ value: String, max: Int = 4096) throws {
        guard value.utf8.count <= max, !value.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw SchemaError.invalid("string limit")
        }
    }
    private static func unique(_ ids: [UUID]) throws {
        guard ids.count <= maxRecords, Set(ids).count == ids.count else { throw SchemaError.invalid("duplicate/too many IDs") }
    }
    private static func projects(_ root: URL) throws -> [PersonalLibraryApp] {
        let url = root.appendingPathComponent("library.json")
        let items = fileExists(url) ? try read([PersonalLibraryApp].self, url) : []
        try unique(items.map(\.id))
        for item in items {
            try text(item.name); try text(item.bundleID, max: 1024); try text(item.version, max: 256)
            guard item.date.timeIntervalSinceReferenceDate.isFinite,
                  item.lastSignedAt?.timeIntervalSinceReferenceDate.isFinite != false else { throw SchemaError.invalid("date") }
            if let name = item.originalFileName {
                try text(name, max: 240)
                guard !name.isEmpty, !name.contains("/"), !name.contains("\\"),
                      name != ".", name != ".." else { throw SchemaError.invalid("original filename") }
            }
        }
        return items
    }
    private static func additions(_ root: URL) throws -> [IPATweak] {
        let url = root.appendingPathComponent("index.json")
        let items = fileExists(url) ? try read([IPATweak].self, url) : []
        try unique(items.map(\.id))
        for item in items {
            try text(item.name)
            guard !item.roots.isEmpty, item.roots.count <= 1000,
                  Set(item.roots.map { $0.lowercased() }).count == item.roots.count,
                  item.addedAt.timeIntervalSinceReferenceDate.isFinite else { throw SchemaError.invalid("addition roots/date") }
            for path in item.roots {
                guard PortableBackup43.permitted(path) else { throw SchemaError.invalid("addition path") }
                for other in item.roots where path != other {
                    guard !path.lowercased().hasPrefix(other.lowercased() + "/") else { throw SchemaError.invalid("overlapping roots") }
                }
            }
            if let hash = item.contentID {
                guard hash.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                    throw SchemaError.invalid("content fingerprint")
                }
            }
        }
        return items
    }
    private static func names(_ id: UUID) -> [String] {
        let s = id.uuidString
        return [s + ".ipa", "project-" + s + ".json", "icon-" + s + ".png", s + ".ipa.mirsa-original.sha256"]
    }
    private static func safeRelative(_ value: String) throws {
        guard PortableBackup43.safePath(value) else { throw SchemaError.invalid("relative reference") }
    }
    private static func component(_ value: String, allowed: Set<UUID>, components: Set<String>) throws {
        let pieces = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard pieces.count == 2, let id = UUID(uuidString: String(pieces[0])), allowed.contains(id) else {
            throw SchemaError.invalid("component reference")
        }
        try safeRelative(String(pieces[1]))
        guard components.contains(value) else { throw SchemaError.invalid("unknown addition component") }
    }
    /// Decode the real native type, then canonical re-encode so unknown injected
    /// keys cannot become future native schema fields. External resources fail closed.
    private static func draft(_ file: URL, allowedItems: [IPATweak]) throws -> PersonalProjectDraft {
        let allowedAdditions = Set(allowedItems.map(\.id))
        let components = Set(allowedItems.flatMap { item in item.roots.map { item.id.uuidString + ":" + $0 } })
        let value = try read(PersonalProjectDraft.self, file)
        guard value.soundReplacements?.isEmpty != false,
              value.bundleOverlay?.isEmpty != false,
              value.additionalProfileIDs?.isEmpty != false else { throw SchemaError.unsupportedResources }
        for string in [value.name, value.bundleID, value.version, value.outputFilename, value.minimumOS,
                       value.workspaceNote ?? "", value.customEntitlementsName ?? ""] { try text(string) }
        try unique(value.tweakIDs)
        guard Set(value.tweakIDs).isSubset(of: allowedAdditions),
              Set(value.appliedTweakIDs ?? []).isSubset(of: allowedAdditions) else { throw SchemaError.invalid("missing addition") }
        if let icon = value.iconPNG, icon.count > 2 * 1024 * 1024 { throw SchemaError.invalid("icon limit") }
        if let entitlements = value.customEntitlements {
            guard entitlements.count <= 65_536,
                  (try PropertyListSerialization.propertyList(from: entitlements, options: [], format: nil)) is [String: Any] else {
                throw SchemaError.invalid("entitlements")
            }
        }
        guard value.exportExtension == nil || ["ipa", "tipa"].contains(value.exportExtension!) else { throw SchemaError.invalid("export extension") }
        for entry in value.existingLibraryEdits ?? [] {
            try safeRelative(entry.owner)
            for path in entry.removed + entry.order + (entry.disabled ?? []) {
                try loadPath(path)
            }
        }
        for id in (value.excludedRoots ?? []) + (value.componentOrder ?? []) {
            try component(id, allowed: allowedAdditions, components: components)
        }
        for (id, method) in value.injectionMethods ?? [:] {
            try component(id, allowed: allowedAdditions, components: components)
            guard ["direct", "load_control", "shared_library", "separate_extension"].contains(method) else {
                throw SchemaError.invalid("injection method")
            }
        }
        for (id, targets) in value.injectionProcessTargets ?? [:] {
            try component(id, allowed: allowedAdditions, components: components)
            guard targets.count <= 100 else { throw SchemaError.invalid("target count") }
            for target in targets { try safeRelative(target) }
        }
        for (id, target) in value.injectionSharedTargets ?? [:] {
            try component(id, allowed: allowedAdditions, components: components)
            // Current native selectionID is base64(JSON([binaryID] + processIDs)).
            if let data = Data(base64Encoded: target),
               let identities = try? JSONDecoder().decode([String].self, from: data) {
                guard !identities.isEmpty, identities.count <= 100 else { throw SchemaError.invalid("shared targets") }
                for identity in identities { try safeRelative(identity) }
            } else { try safeRelative(target) }
        }
        for (id, target) in value.tweakTargets ?? [:] {
            try component(id, allowed: allowedAdditions, components: components)
            try safeRelative(target)
        }
        for (id, replacement) in value.originalPluginReplacements ?? [:] {
            try component(id, allowed: allowedAdditions, components: components)
            try safeRelative(replacement.owner); try safeRelative(replacement.bundledPath)
            try loadPath(replacement.loadPath)
            for hash in [replacement.originalSha256, replacement.sourceSha256] {
                guard hash.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                    throw SchemaError.invalid("replacement hash")
                }
            }
        }
        return value
    }
    private static func loadPath(_ path: String) throws {
        try text(path, max: 1024)
        // Absolute system Mach-O install names are identities, not filesystem
        // restore destinations. Never resolve or copy them.
        if path.hasPrefix("/System/Library/") || path.hasPrefix("/usr/lib/") {
            guard !path.split(separator: "/").contains(".."), !path.contains("\\") else { throw SchemaError.invalid("load identity") }
        } else {
            var relative = path
            for prefix in ["@rpath/", "@loader_path/", "@executable_path/"] where relative.hasPrefix(prefix) {
                relative = String(relative.dropFirst(prefix.count)); break
            }
            try safeRelative(relative)
        }
    }

    static func snapshot(selectedProjectIDs: Set<UUID>, selectedAdditionIDs: Set<UUID>,
                         sections: Set<Section>, destination: URL) throws -> [Section: URL] {
        try snapshot(selectedProjectIDs: selectedProjectIDs, selectedAdditionIDs: selectedAdditionIDs,
                     sections: sections, destination: destination, nativeRoots: trustedRoots())
    }
    /// Injectable root map for production-schema runtime tests.
    static func snapshot(selectedProjectIDs: Set<UUID>, selectedAdditionIDs: Set<UUID>,
                         sections: Set<Section>, destination: URL,
                         nativeRoots: [Section: URL]) throws -> [Section: URL] {
        let wantsProjects = sections.contains(.lists) || sections.contains(.workspaces)
        guard !wantsProjects || (sections.contains(.lists) && sections.contains(.workspaces)),
              wantsProjects || selectedProjectIDs.isEmpty,
              sections.contains(.staged) || selectedAdditionIDs.isEmpty,
              selectedProjectIDs.count <= maxRecords, selectedAdditionIDs.count <= maxRecords else {
            throw SchemaError.invalid("explicit section/ID selection")
        }
        try ensureDirectory(destination)
        guard try fm.contentsOfDirectory(atPath: destination.path).isEmpty else { throw SchemaError.invalid("snapshot destination not empty") }
        let budget = SnapshotBudget()
        var result: [Section: URL] = [:], complete = false
        defer { if !complete { for root in result.values { try? fm.removeItem(at: root) } } }
        for section in [Section.lists, .workspaces, .staged] where sections.contains(section) {
            guard let root = nativeRoots[section] else { throw SchemaError.invalid("native root absent") }
            try PortableBackup43.checkedRoot(root)
            let target = destination.appendingPathComponent(section.rawValue, isDirectory: true)
            try ensureDirectory(target); result[section] = target
        }
        if wantsProjects {
            guard let listRoot = nativeRoots[.lists], let projectRoot = nativeRoots[.workspaces] else { throw SchemaError.invalid("roots") }
            let existing = try projects(listRoot)
            guard selectedProjectIDs.isSubset(of: Set(existing.map(\.id))) else { throw SchemaError.invalid("unknown selected project") }
            let chosen = existing.filter { selectedProjectIDs.contains($0.id) }
            let selectedItems = try nativeRoots[.staged].map { try additions($0).filter { selectedAdditionIDs.contains($0.id) } } ?? []
            guard Set(selectedItems.map(\.id)) == selectedAdditionIDs else { throw SchemaError.invalid("unknown selected additions") }
            try write(chosen, result[.lists]!.appendingPathComponent("library.json"), budget: budget)
            for item in chosen {
                let folder = projectRoot.appendingPathComponent(item.id.uuidString, isDirectory: true)
                let migrated = fileExists(folder.appendingPathComponent(item.filename))
                if migrated { try PortableBackup43.checkedRoot(folder) }
                let out = result[.workspaces]!.appendingPathComponent(item.id.uuidString, isDirectory: true)
                try ensureDirectory(out)
                for name in names(item.id) {
                    let moved = folder.appendingPathComponent(name)
                    let legacy = listRoot.appendingPathComponent(name)
                    let source = migrated && (fileExists(moved) || !fileExists(legacy)) ? moved : legacy
                    guard fileExists(source) else {
                        if name == item.filename { throw SchemaError.invalid("missing project IPA") }
                        continue
                    }
                    let target = out.appendingPathComponent(name)
                    if name.hasSuffix(".json") {
                        try write(draft(source, allowedItems: selectedItems), target, budget: budget)
                    } else {
                        try writeBytes(PortableBackup43.regularData(source), to: target, budget: budget)
                    }
                }
            }
        }
        if let out = result[.staged], let root = nativeRoots[.staged] {
            let existing = try additions(root)
            guard selectedAdditionIDs.isSubset(of: Set(existing.map(\.id))) else { throw SchemaError.invalid("unknown selected addition") }
            let chosen = existing.filter { selectedAdditionIDs.contains($0.id) }
            try write(chosen, out.appendingPathComponent("index.json"), budget: budget)
            for item in chosen {
                for path in item.roots {
                    try copyPayload(root.appendingPathComponent(item.id.uuidString).appendingPathComponent(path),
                                    to: out.appendingPathComponent(item.id.uuidString).appendingPathComponent(path), budget: budget)
                }
            }
        }
        complete = true
        return result
    }
    private static func copyPayload(_ source: URL, to target: URL, budget: SnapshotBudget) throws {
        let attrs = try fm.attributesOfItem(atPath: source.path)
        if attrs[.type] as? FileAttributeType == .typeDirectory {
            try PortableBackup43.checkedRoot(source)
            let files = try PortableBackup43.walk(source)
            // A secret-named file must cause rejection, never a silently incomplete framework.
            let count = try PortableBackup43.walkStrict(source)
            var walked = 0
            guard let enumerator = fm.enumerator(at: source, includingPropertiesForKeys: nil) else { throw SchemaError.invalid("payload") }
            for case let file as URL in enumerator {
                walked += 1
                let relative = String(file.path.dropFirst(source.path.count + 1))
                guard PortableBackup43.permitted(relative) else { throw SchemaError.invalid("excluded payload resource") }
            }
            guard walked == count, !files.isEmpty else { throw SchemaError.invalid("empty/changed addition") }
            for (relative, file) in files {
                let destination = target.appendingPathComponent(relative)
                try ensureDirectory(destination.deletingLastPathComponent())
                try writeBytes(PortableBackup43.regularData(file), to: destination, budget: budget)
            }
        } else {
            try ensureDirectory(target.deletingLastPathComponent())
            try writeBytes(PortableBackup43.regularData(source), to: target, budget: budget)
        }
    }

    /// Validate only incoming paths, not arbitrary preserved native files. The
    /// callback MUST receive the core's integrity-checked manifest path set. Selected
    /// ID sets can additionally bind a host's per-record restore confirmation.
    static func validateStaged(section: Section, directory: URL, incomingPaths: Set<String>,
                               selectedProjectIDs: Set<UUID>? = nil, selectedAdditionIDs: Set<UUID>? = nil) throws {
        try validateStaged(section: section, directory: directory, incomingPaths: incomingPaths,
                           selectedProjectIDs: selectedProjectIDs, selectedAdditionIDs: selectedAdditionIDs,
                           nativeRoots: trustedRoots())
    }
    static func validateStaged(section: Section, directory: URL, incomingPaths: Set<String>,
                               selectedProjectIDs: Set<UUID>? = nil, selectedAdditionIDs: Set<UUID>? = nil,
                               nativeRoots: [Section: URL]) throws {
        guard incomingPaths.count <= PortableBackup43.maxEntries,
              incomingPaths.allSatisfy({ PortableBackup43.permitted($0) }) else { throw SchemaError.invalid("incoming paths") }
        switch section {
        case .lists:
            guard incomingPaths == ["library.json"], let current = nativeRoots[.lists] else { throw SchemaError.invalid("list payload paths") }
            let imported = try projects(directory)
            let ids = Set(imported.map(\.id))
            if let selectedProjectIDs, ids != selectedProjectIDs { throw SchemaError.invalid("selected project IDs") }
            let old = try projects(current)
            let paired = directory.deletingLastPathComponent().appendingPathComponent("new-workspaces")
            guard ids.isEmpty || fileExists(paired) else { throw SchemaError.invalid("list without workspace transaction") }
            try unique((old.filter { !ids.contains($0.id) } + imported).map(\.id))
            try write(old.filter { !ids.contains($0.id) } + imported, directory.appendingPathComponent("library.json"))
            // Canonical restored workspace files must not fall back to stale legacy
            // drafts/icons. Removal is confined to selected known native filenames.
            for id in ids {
                for name in names(id) {
                    let file = directory.appendingPathComponent(name)
                    if fileExists(file) { try fm.removeItem(at: file) }
                }
            }
        case .workspaces:
            var ids = Set<UUID>()
            for path in incomingPaths {
                let pieces = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                guard pieces.count == 2, let id = UUID(uuidString: pieces[0]), id.uuidString == pieces[0],
                      names(id).contains(pieces[1]) else { throw SchemaError.invalid("workspace payload path") }
                ids.insert(id)
            }
            if let selectedProjectIDs, ids != selectedProjectIDs { throw SchemaError.invalid("selected workspace IDs") }
            // The core stages every selected section before any validation callback.
            // Native schema pair requires the sibling staged list index.
            let stagedLists = directory.deletingLastPathComponent().appendingPathComponent("new-lists")
            guard fileExists(stagedLists.appendingPathComponent("library.json")) else { throw SchemaError.invalid("workspace without list transaction") }
            let listIDs = Set(try projects(stagedLists).map(\.id))
            guard ids.isSubset(of: listIDs) else { throw SchemaError.invalid("workspace absent from index") }
            let stagedAdditions = directory.deletingLastPathComponent().appendingPathComponent("new-staged")
            let currentItems = try nativeRoots[.staged].map { try additions($0) } ?? []
            let incomingItems = fileExists(stagedAdditions) ? try additions(stagedAdditions) : []
            let incomingIDs = Set(incomingItems.map(\.id))
            let allowed = currentItems.filter { !incomingIDs.contains($0.id) } + incomingItems
            // Even trusted index references must still resolve to inert payloads.
            for item in allowed {
                let root = incomingIDs.contains(item.id) ? stagedAdditions : nativeRoots[.staged]!
                for path in item.roots {
                    let file = root.appendingPathComponent(item.id.uuidString).appendingPathComponent(path)
                    guard fileExists(file) else { throw SchemaError.invalid("missing indexed addition payload") }
                    let attrs = try fm.attributesOfItem(atPath: file.path)
                    if attrs[.type] as? FileAttributeType == .typeDirectory { try PortableBackup43.checkedRoot(file) }
                    else { _ = try PortableBackup43.regularData(file) }
                }
            }
            for id in ids {
                let folder = directory.appendingPathComponent(id.uuidString, isDirectory: true)
                try PortableBackup43.checkedRoot(folder)
                guard incomingPaths.contains(id.uuidString + "/" + id.uuidString + ".ipa") else { throw SchemaError.invalid("missing imported IPA") }
                for name in names(id) {
                    let file = folder.appendingPathComponent(name)
                    if !incomingPaths.contains(id.uuidString + "/" + name) {
                        if fileExists(file) { try fm.removeItem(at: file) }
                    } else if name.hasSuffix(".json") {
                        try write(draft(file, allowedItems: allowed), file)
                    } else {
                        _ = try PortableBackup43.regularData(file)
                    }
                }
            }
        case .staged:
            guard incomingPaths.contains("index.json"), let current = nativeRoots[.staged] else { throw SchemaError.invalid("addition index") }
            let imported = try additions(directory), old = try additions(current)
            let ids = Set(imported.map(\.id))
            if let selectedAdditionIDs, ids != selectedAdditionIDs { throw SchemaError.invalid("selected addition IDs") }
            for path in incomingPaths where path != "index.json" {
                guard imported.contains(where: { item in
                    item.roots.contains { root in
                        let base = item.id.uuidString + "/" + root
                        return path == base || path.hasPrefix(base + "/")
                    }
                }) else { throw SchemaError.invalid("undeclared addition payload") }
            }
            for item in imported {
                let itemDirectory = directory.appendingPathComponent(item.id.uuidString)
                if fileExists(itemDirectory) {
                    try PortableBackup43.checkedRoot(itemDirectory)
                    guard let enumerator = fm.enumerator(at: itemDirectory, includingPropertiesForKeys: nil) else { throw SchemaError.invalid("addition directory") }
                    var stale: [URL] = []
                    for case let file as URL in enumerator {
                        let attrs = try fm.attributesOfItem(atPath: file.path)
                        let relative = String(file.path.dropFirst(directory.path.count + 1))
                        if attrs[.type] as? FileAttributeType == .typeRegular, !incomingPaths.contains(relative) { stale.append(file) }
                    }
                    for file in stale { try fm.removeItem(at: file) }
                }
                for path in item.roots {
                    let relative = item.id.uuidString + "/" + path
                    let file = directory.appendingPathComponent(relative)
                    let attrs = try fm.attributesOfItem(atPath: file.path)
                    if attrs[.type] as? FileAttributeType == .typeDirectory {
                        try PortableBackup43.checkedRoot(file)
                        let files = try PortableBackup43.walk(file)
                        guard !files.isEmpty else { throw SchemaError.invalid("empty addition") }
                        for (suffix, data) in files {
                            guard incomingPaths.contains(relative + "/" + suffix) else { throw SchemaError.invalid("addition relies on stale files") }
                            _ = try PortableBackup43.regularData(data)
                        }
                    } else {
                        guard incomingPaths.contains(relative) else { throw SchemaError.invalid("missing addition payload") }
                        _ = try PortableBackup43.regularData(file)
                    }
                }
            }
            try unique((old.filter { !ids.contains($0.id) } + imported).map(\.id))
            try write(old.filter { !ids.contains($0.id) } + imported, directory.appendingPathComponent("index.json"))
        case .settings, .files:
            throw SchemaError.invalid("host-owned section")
        }
    }
}
