#!/usr/bin/env python3
"""Execute production storage deletion, ownership resolution and pruning offline.
UI state/scan refresh and backup ownership are doubles. Filesystem validation,
project fence, target routing, deletion and prune bodies are production Swift.
Only this harness's temporary fixtures are removed. Not an Apple SDK test.
"""
from pathlib import Path
import os, shlex, subprocess, tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "ios-app/Apps/MirsaStorageView.swift").read_text()
delete_body = source[source.index("    enum DeletableTarget"):source.index("\n}\n\n// MARK: - Views")]
signed_validator = source[source.index("    private nonisolated static func validatedSignedIPA"):source.index("    private nonisolated static func scanOriginals")]
tweaks_source = (root / "ios-app/Apps/IPATweakLibrary.swift").read_text()
start = tweaks_source.index("struct IPATweak:")
tweak_model = tweaks_source[start:tweaks_source.index("\n}", start) + 2]
harness = tweak_model + r'''
import Foundation
enum MirsaStorageCategory: Hashable { case projects, signed, originals, tweaks, cache, translations, certificates }
struct MirsaStorageItem {
    let url: URL; let name: String; let size: Int64; let category: MirsaStorageCategory
    var scannedModification: Date? = nil
    var isPartial = false
    // Deliberately wrong/absent display metadata must never authorize deletion.
    var libraryAppID: UUID? = nil
}
func tr(_ en: String, _ ar: String) -> String { en }
@MainActor final class PortableBackup43Ownership {
    static let shared = PortableBackup43Ownership()
    var active = Set<UUID>()
    var blocked = false
    func beginMutation() throws -> UUID {
        if blocked { throw CocoaError(.fileWriteNoPermission) }
        let id = UUID(); active.insert(id); return id
    }
    func endMutation(_ id: UUID) { precondition(active.remove(id) != nil) }
}
// Shared-tweak paths execute with the real resolver/root in
// test-project-tweak-deletion62.py. This project-only harness fails closed.
@MainActor final class PersonalAppsLibrary {
    static let shared = PersonalAppsLibrary()
    func beginReferencedTweakDeletion(_ ids: Set<UUID>) throws -> [UUID: PersonalProjectMutationFence.Lease] {
        throw PersonalProjectMutationFence.AccessError.unavailable
    }
}
@MainActor final class Storage {
    nonisolated static let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("storage62-\(UUID())")
    nonisolated static let appSupport = base.appendingPathComponent("Support")
    nonisolated static let documents = base.appendingPathComponent("Documents")
    nonisolated static let caches = base.appendingPathComponent("Caches")
    nonisolated static let personalAppsRoot = appSupport.appendingPathComponent("MirsaPersonalApps")
    nonisolated static let projectsRoot = documents.appendingPathComponent("Projects")
    nonisolated static let airCardRoot = appSupport.appendingPathComponent("AirCardApps")
    nonisolated static let signedExportsRoot = appSupport.appendingPathComponent("MirsaSignedExports")
    nonisolated static let tweakLibraryRoot = appSupport.appendingPathComponent("MirsaTweakLibrary")
    enum MirsaManagedTmp { nonisolated static var root: URL { Storage.base.appendingPathComponent("tmp") } }
    nonisolated static let protectedNames: Set<String> = ["library.json", "apps.json", "index.json"]
    nonisolated static let translationFileNames: Set<String> = ["MirsaTranslations.json"]
    var deleting = false, scanning = false
    var scanTask: Task<Void, Never>?
    var items: [MirsaStorageCategory: [MirsaStorageItem]] = [:]
    var sizes: [MirsaStorageCategory: Int64] = [:]
    var selection = Set<URL>()
    var total: Int64 = 0
    var lastResult: String?
    var inUse = Set<URL>()
    func isInUse(_ item: MirsaStorageItem) -> Bool { inUse.contains(item.url) }
    func scan(preservingResult: Bool) {}
    nonisolated static func format(_ bytes: Int64) -> String { String(bytes) }
''' + signed_validator + delete_body + r'''
    // This test-only entry calls the actual private pruner without rewriting it.
    nonisolated static func prune(_ ids: Set<UUID>, leases: [UUID: PersonalProjectMutationFence.Lease]) throws -> Set<UUID> {
        try pruneDeletedProjectsAndContainers(projectUUIDs: ids, containerAppIDs: [], tweakUUIDs: [], projectLeases: leases)
    }
}
func rejects(_ operation: () throws -> Void) {
    do { try operation(); preconditionFailure("expected rejection") } catch {}
}
@main struct Check {
    @MainActor static func main() async throws {
        let fm = FileManager.default, fence = PersonalProjectMutationFence.shared
        defer { try? fm.removeItem(at: Storage.base) }
        for url in [Storage.personalAppsRoot, Storage.projectsRoot, Storage.signedExportsRoot] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let one = UUID(), two = UUID(), missing = UUID()
        let open = PersonalProjectPolicy()
        let locked = PersonalProjectPolicy(isLocked: true)
        let archived = PersonalProjectPolicy(isArchived: true)
        let engine = Storage()
        let icon = Storage.personalAppsRoot.appendingPathComponent("icon-\(one).png")
        let draft = Storage.personalAppsRoot.appendingPathComponent("project-\(one).json")
        let ipa = Storage.personalAppsRoot.appendingPathComponent("\(one).ipa")
        let sha = Storage.personalAppsRoot.appendingPathComponent("\(one).ipa.mirsa-original.sha256")
        let folder = Storage.projectsRoot.appendingPathComponent(one.uuidString)
        let index = Storage.personalAppsRoot.appendingPathComponent("library.json")
        func row(_ url: URL, _ category: MirsaStorageCategory = .projects) throws -> MirsaStorageItem {
            let info = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            return MirsaStorageItem(url: url, name: url.lastPathComponent,
                size: info.isDirectory == true ? 0 : Int64(info.fileSize ?? 0), category: category,
                libraryAppID: two)
        }
        func write(_ url: URL) throws { try Data("test".utf8).write(to: url) }
        func reset(_ policy: PersonalProjectPolicy = PersonalProjectPolicy()) throws {
            try fence.replaceSnapshot([one: policy, two: open])
            for file in [icon, draft, ipa, sha] { try write(file) }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: [["id": one.uuidString], ["id": two.uuidString]]).write(to: index)
        }
        // Actual deleteSelected rejects all legacy companions despite forged row
        // metadata, and the project folder, before performing any unlink.
        for policy in [locked, archived] {
            try reset(policy)
            let before = try Data(contentsOf: index)
            await engine.deleteSelected(try [icon, draft, ipa, sha, folder].map { try row($0) })
            for file in [icon, draft, ipa, sha, folder] { precondition(fm.fileExists(atPath: file.path)) }
            let after = try Data(contentsOf: index); precondition(before == after)
            precondition(engine.lastResult?.contains("Deleted 0 items.") == true)
        }
        print("PASS actual storage deletion rejects locked/archived folder, IPA, icon, draft and SHA companion")
        try reset()
        let scheduled = try fence.ticket(for: one)
        let worker = try fence.begin(scheduled)
        await engine.deleteSelected([try row(icon)])
        precondition(fm.fileExists(atPath: icon.path))
        fence.end(worker)
        await engine.deleteSelected([try row(icon)])
        precondition(!fm.fileExists(atPath: icon.path))
        rejects { _ = try fence.begin(scheduled) }
        precondition(fm.fileExists(atPath: ipa.path))
        print("PASS active worker blocks exclusive storage delete; companion deletion invalidates queued writes")
        try reset()
        let unknown = Storage.personalAppsRoot.appendingPathComponent("unknown.dat")
        let missingFile = Storage.personalAppsRoot.appendingPathComponent("icon-\(missing).png")
        try write(unknown); try write(missingFile)
        await engine.deleteSelected([try row(unknown), try row(missingFile)])
        precondition(fm.fileExists(atPath: unknown.path) && fm.fileExists(atPath: missingFile.path))
        let outside = Storage.base.appendingPathComponent("outside.png"); try write(outside)
        try fm.removeItem(at: icon); try fm.createSymbolicLink(at: icon, withDestinationURL: outside)
        await engine.deleteSelected([try row(icon)])
        precondition(fm.fileExists(atPath: outside.path))
        try fm.removeItem(at: icon)
        print("PASS unknown/missing owner and symlink fail closed without trusting scan metadata")
        try reset()
        let queued = try fence.ticket(for: one)
        await engine.deleteSelected([try row(folder)])
        precondition(!fm.fileExists(atPath: folder.path) && fm.fileExists(atPath: ipa.path))
        rejects { _ = try fence.begin(queued) }
        let remaining = try fence.policy(for: one); precondition(remaining == open)
        // Last IPA removal prunes only this project's companions and index row.
        await engine.deleteSelected([try row(ipa)])
        for file in [ipa, icon, draft, sha] { precondition(!fm.fileExists(atPath: file.path)) }
        let kept = try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [[String: String]]
        precondition(kept == [["id": two.uuidString]])
        rejects { _ = try fence.ticket(for: one) }
        print("PASS project deletion retains lease through companion/index prune and removes fence entry only when fully gone")
        try reset()
        let beforePrune = try Data(contentsOf: index)
        rejects { _ = try Storage.prune([one], leases: [:]) }
        let ordinary = try fence.begin(fence.ticket(for: one))
        rejects { _ = try Storage.prune([one], leases: [one: ordinary]) }
        fence.end(ordinary)
        let exclusive = try fence.begin(fence.ticket(for: one), exclusive: true)
        rejects { _ = try Storage.prune([two], leases: [two: exclusive]) }
        fence.end(exclusive)
        let afterPrune = try Data(contentsOf: index); precondition(beforePrune == afterPrune)
        // Actual validator only accepts an immediate project folder/file.
        let escaped = Storage.base.appendingPathComponent("unmanaged.ipa"); try write(escaped)
        await engine.deleteSelected([try row(escaped)])
        precondition(fm.fileExists(atPath: escaped.path))
        print("PASS pruner rejects missing/nonexclusive/wrong-project lease; unmanaged paths rejected")
        // Pointer ownership can span more than one project. A blocked second
        // owner must roll back any first acquired lease before returning.
        try reset()
        let exportDir = Storage.signedExportsRoot.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: exportDir, withIntermediateDirectories: true)
        let export = exportDir.appendingPathComponent("out.ipa"); try write(export)
        let relative = exportDir.lastPathComponent + "/out.ipa"
        let key1 = "mirsa.project.signed." + one.uuidString
        let key2 = "mirsa.project.signed." + two.uuidString
        defer { UserDefaults.standard.removeObject(forKey: key1); UserDefaults.standard.removeObject(forKey: key2) }
        UserDefaults.standard.set(relative, forKey: key1)
        UserDefaults.standard.set(relative, forKey: key2)
        let first = [one, two].sorted { $0.uuidString < $1.uuidString }[0]
        let second = first == one ? two : one
        try fence.setPolicy(locked, for: second) { _ in }
        await engine.deleteSelected([try row(export, .signed)])
        precondition(fm.fileExists(atPath: export.path))
        let rollbackProof = try fence.begin(fence.ticket(for: first), exclusive: true); fence.end(rollbackProof)
        precondition(UserDefaults.standard.string(forKey: key1) == relative)
        try fence.setPolicy(open, for: second) { _ in }
        await engine.deleteSelected([try row(export, .signed)])
        precondition(!fm.fileExists(atPath: export.path))
        precondition(UserDefaults.standard.string(forKey: key1) == nil && UserDefaults.standard.string(forKey: key2) == nil)
        print("PASS signed-output pointer owners share exclusive deletion guard; partial-acquisition rollback")
        // Prune I/O failure after unlink must keep all new writers closed.
        try reset()
        try fm.removeItem(at: ipa) // only folder remains
        try Data("broken".utf8).write(to: index)
        await engine.deleteSelected([try row(folder)])
        rejects { _ = try fence.ticket(for: one) }
        rejects { _ = try fence.ticket(for: two) }
        let unchangedBroken = try String(contentsOf: index, encoding: .utf8)
        precondition(unchangedBroken == "broken" && engine.lastResult?.contains("Deleted 0 items.") == true)
        precondition(PortableBackup43Ownership.shared.active.isEmpty)
        print("PASS index-prune failure propagates and invalidates stale snapshot; no root/project lease leaks")
        // Also compile/runtime-check exclusive validator and generation bump.
        try reset()
        let stale = try fence.ticket(for: one)
        let lease = try fence.begin(stale, exclusive: true)
        try fence.validateExclusive(lease, for: one)
        try fence.invalidateQueued(lease)
        fence.end(lease)
        rejects { try fence.validateExclusive(lease, for: one) }
        rejects { try fence.invalidateQueued(lease) }
        rejects { _ = try fence.begin(stale) }
        PortableBackup43Ownership.shared.blocked = true
        await engine.deleteSelected([try row(icon)])
        precondition(fm.fileExists(atPath: icon.path))
        PortableBackup43Ownership.shared.blocked = false
        print("PASS released lease cannot prune/invalidate; backup ownership rejection happens before unlink")
    }
}
'''
runner = shlex.split(os.environ.get("SWIFT_RUNNER", ""))
with tempfile.TemporaryDirectory(prefix="mirsa62-storage-fence-") as temp:
    test, binary = Path(temp)/"test.swift", Path(temp)/"test"
    test.write_text(harness)
    production = [root/"ios-app/Apps"/name for name in (
        "PersonalLibraryApp.swift", "PersonalProjectMutationFence.swift", "MirsaStorageScanIO.swift")]
    subprocess.run(runner+["swiftc", "-swift-version", "5", "-parse-as-library"]+
                   list(map(str, production))+[str(test), "-o", str(binary)], check=True, timeout=90)
    subprocess.run(runner+[str(binary)], check=True, timeout=30)
