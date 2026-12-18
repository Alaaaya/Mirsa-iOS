#!/usr/bin/env python3
"""Execute actual shared-source delete and reference resolver with real disk,
Codable drafts, root ownership, project fences and pending draft writers.
UI/lifecycle/path registration are fixtures, not Apple/device proof.
"""
from pathlib import Path
import os, shlex, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
apps = root / "ios-app/Apps"
def declaration(file, prefix):
    source = (apps / file).read_text()
    start = source.index(prefix)
    return source[start:source.index("\n}", start) + 2]
hub = (apps / "PersonalAppsHub.swift").read_text()
resolver = hub[hub.index("    /// Caller retains root ownership."):hub.rindex("\n}")]
access = hub[hub.index("    func mutationTicket("):hub.index("    /// Policy is durable")]
tweaks = (apps / "IPATweakLibrary.swift").read_text()
delete = tweaks[tweaks.index("    func delete("):tweaks.index("    /// Stable per-component")]
save = tweaks[tweaks.index("    private func save("):tweaks.index("    func delete(")]
perf = (apps / "PersonalProjectPerformance.swift").read_text()
writer = perf[perf.index("@MainActor\nfinal class PersonalProjectDraftWriter"):perf.index("/// UI metadata only.")]
schema = declaration("IPATweakLibrary.swift", "struct IPATweak:")
for file, prefix in [
    ("PersonalProjectOptions.swift", "struct PersonalProjectDraft:"),
    ("PersonalProjectOptions.swift", "struct ExistingLibraryExpectedTarget:"),
    ("PersonalProjectOptions.swift", "struct ExistingLibraryEdit:"),
    ("SigningSoundStore.swift", "struct SigningSoundReplacement:"),
    ("InjectionMethod.swift", "struct OriginalPluginReplacement:"),
]:
    schema += "\n" + declaration(file, prefix)
schema += "\n" + next(line for line in (apps / "PersonalProjectOptions.swift").read_text().splitlines() if line.startswith("enum PersonalGameMode:"))
schema += "\n" + (apps / "BundleFileModel.swift").read_text()
schema += "\n" + (apps / "SigningTools43Entitlements.swift").read_text()
shim = r'''
import Foundation
protocol ObservableObject {}
func personalText(_ a: String, _ b: String) -> String { a }
final class NSHashTable<T: AnyObject> {
    final class Weak { weak var value: T?; init(_ value: T) { self.value = value } }
    var values: [Weak] = []
    static func weakObjects() -> NSHashTable<T> { NSHashTable<T>() }
    func add(_ value: T) { values.append(Weak(value)) }
    var allObjects: [T] { values.compactMap { $0.value } }
}
@MainActor final class PersonalAppsLibrary {
    static let shared = PersonalAppsLibrary()
    let root = Storage.personalAppsRoot
    var apps: [PersonalLibraryApp] = []
    var loadError: String?
    var index: URL { root.appendingPathComponent("library.json") }
    let mutationFence = PersonalProjectMutationFence.shared
    func draftURL(_ app: PersonalLibraryApp) -> URL { root.appendingPathComponent("project-\(app.id).json") }
''' + access + resolver + r'''
}
@MainActor final class Tweaks {
    static var root: URL { Storage.tweakLibraryRoot }
    var items: [IPATweak] = []
    var loadError: String?
''' + save + delete + "\n}\n" + writer
# Reuse the storage harness's UI/scan scaffolding, not its ownership or
# fail-closed resolver doubles. Actual deletion/router/pruner bodies follow.
storage_test = (root / "scripts/test-project-storage-fence62.py").read_text()
prelude = storage_test.split("harness = tweak_model + r'''", 1)[1].split("''' + signed_validator", 1)[0]
data_types = prelude[:prelude.index("@MainActor final class PortableBackup43Ownership")]
storage_class = prelude[prelude.index("@MainActor final class Storage"):]
storage_source = (apps / "MirsaStorageView.swift").read_text()
validator = storage_source[storage_source.index("    private nonisolated static func validatedSignedIPA"):storage_source.index("    private nonisolated static func scanOriginals")]
body = storage_source[storage_source.index("    enum DeletableTarget"):storage_source.index("\n}\n\n// MARK: - Views")]
shim += data_types + storage_class + validator + body + "\n}\n"
test = r'''
@main struct Check {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let library = PersonalAppsLibrary.shared
        let fence = library.mutationFence, ownership = PortableBackup43Ownership.shared
        try ownership.configureStartupRecovery {}
        try fm.createDirectory(at: Tweaks.root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: Storage.base) }
        try fm.createDirectory(at: library.root, withIntermediateDirectories: true)
        let tweaks = Tweaks(), item = IPATweak(id: UUID(), name: "shared", roots: ["source.dylib"], addedAt: Date(), packageOnlyCode: true)
        let independent = IPATweak(id: UUID(), name: "other", roots: ["other.dylib"], addedAt: Date(), packageOnlyCode: true)
        let ids = [UUID(), UUID(), UUID()].sorted { $0.uuidString < $1.uuidString }
        library.apps = ids.map { PersonalLibraryApp(id: $0, name: "Test", bundleID: "org.test", version: "1", signed: false, date: Date()) }
        let source = Tweaks.root.appendingPathComponent(item.id.uuidString)
        let tweakIndex = Tweaks.root.appendingPathComponent("index.json")
        func encode<T: Encodable>(_ value: T, _ path: URL) throws { try JSONEncoder().encode(value).write(to: path, options: .atomic) }
        func bytes(_ path: URL) -> Data { try! Data(contentsOf: path) }
        func rejects(_ work: () throws -> Void) {
            let before = bytes(tweakIndex)
            do { try work(); preconditionFailure("must fail closed") } catch {}
            precondition(bytes(tweakIndex) == before && fm.fileExists(atPath: source.path))
            precondition(tweaks.items.map(\.id) == [item.id, independent.id])
            precondition(ownership.activeMutationCountForTesting == 0)
        }
        func reset() throws {
            library.loadError = nil; tweaks.loadError = nil
            for i in library.apps.indices { library.apps[i].projectPolicy = .init() }
            try fence.replaceSnapshot(Dictionary(uniqueKeysWithValues: ids.map { ($0, PersonalProjectPolicy()) }))
            try encode(library.apps, library.index)
            for (i, app) in library.apps.enumerated() {
                var draft = PersonalProjectDraft()
                if i < 2 { draft.tweakIDs = [item.id] }
                try encode(draft, library.draftURL(app))
            }
            try fm.createDirectory(at: source, withIntermediateDirectories: true)
            try Data("inert".utf8).write(to: source.appendingPathComponent("source.dylib"))
            tweaks.items = [item, independent]; try encode(tweaks.items, tweakIndex)
        }
        try reset()
        for policy in [PersonalProjectPolicy(isLocked: true), .init(isArchived: true), .init(isLocked: true, isArchived: true)] {
            library.apps[1].projectPolicy = policy; try encode(library.apps, library.index)
            try fence.setPolicy(policy, for: ids[1]) { _ in }
            rejects { try tweaks.delete(item) }
            // The first owner was acquired before the protected second owner.
            let proof = try fence.begin(fence.ticket(for: ids[0]), exclusive: true); fence.end(proof)
            library.apps[1].projectPolicy = .init(); try encode(library.apps, library.index)
            try fence.setPolicy(.init(), for: ids[1]) { _ in }
        }
        let active = try fence.begin(fence.ticket(for: ids[1]))
        rejects { try tweaks.delete(item) }; fence.end(active)
        let proof = try fence.begin(fence.ticket(for: ids[0]), exclusive: true); fence.end(proof)
        print("PASS actual shared-source delete protects lock/archive/both and active workers with multiowner rollback")
        // A deselected, previously signed addition remains a persisted source
        // reference (also validated by the portable-backup native schema).
        try reset()
        for (i, app) in library.apps.enumerated() {
            var draft = PersonalProjectDraft()
            if i == 1 { draft.appliedTweakIDs = [item.id] }
            try encode(draft, library.draftURL(app))
        }
        for policy in [PersonalProjectPolicy(isLocked: true), .init(isArchived: true)] {
            library.apps[1].projectPolicy = policy; try encode(library.apps, library.index)
            try fence.setPolicy(policy, for: ids[1]) { _ in }
            rejects { try tweaks.delete(item) }
        }
        library.apps[1].projectPolicy = .init(); try encode(library.apps, library.index)
        try fence.setPolicy(.init(), for: ids[1]) { _ in }
        let appliedWorker = try fence.begin(fence.ticket(for: ids[1]))
        rejects { try tweaks.delete(item) }; fence.end(appliedWorker)
        let appliedTicket = try fence.ticket(for: ids[1])
        try tweaks.delete(item)
        do { _ = try fence.begin(appliedTicket); preconditionFailure("applied reference ticket revived") } catch {}
        print("PASS applied-only reference protects lock/archive/active worker and invalidates queued generations")
        try reset()
        // An accepted pending draft adds a reference before graph resolution.
        var pending = PersonalProjectDraft(); pending.tweakIDs = [item.id]
        let writer = PersonalProjectDraftWriter(delay: 60_000_000_000)
        precondition(writer.schedule(pending, to: library.draftURL(library.apps[2]), project: ids[2]))
        try fence.setPolicy(.init(isLocked: true), for: ids[0]) { _ in }
        library.apps[0].projectPolicy = .init(isLocked: true); try encode(library.apps, library.index)
        rejects { try tweaks.delete(item) }
        let flushed = try JSONDecoder().decode(PersonalProjectDraft.self, from: bytes(library.draftURL(library.apps[2])))
        precondition(flushed.tweakIDs == [item.id])
        try reset()
        let failing = PersonalProjectDraftWriter(delay: 60_000_000_000) { _, _ in throw CocoaError(.fileWriteNoPermission) }
        precondition(failing.schedule(pending, to: library.draftURL(library.apps[2]), project: ids[2]))
        rejects { try tweaks.delete(item) }
        // Invalidate the failed pending generation without silently dropping accepted work during deletion.
        try fence.setPolicy(.init(), for: ids[2]) { _ in }; try failing.flushStrict()
        print("PASS actual pending writer flush sees newly added references and rejects write failure")
        try Data("corrupt".utf8).write(to: library.draftURL(library.apps[2]))
        rejects { try tweaks.delete(item) }
        try reset()
        try Data("corrupt".utf8).write(to: library.index)
        rejects { try tweaks.delete(item) }
        try reset(); try encode([PersonalLibraryApp](), library.index)
        rejects { try tweaks.delete(item) }
        try reset(); try Data("corrupt".utf8).write(to: tweakIndex)
        rejects { try tweaks.delete(item) }
        try reset(); try encode([item, item], tweakIndex)
        rejects { try tweaks.delete(item) }
        try reset()
        let draftPath = library.draftURL(library.apps[2])
        try fm.removeItem(at: draftPath)
        try fm.createSymbolicLink(at: draftPath, withDestinationURL: library.root.appendingPathComponent("missing"))
        rejects { try tweaks.delete(item) }
        try fm.removeItem(at: draftPath)
        print("PASS corrupt/mismatched/duplicate indices, corrupt unrelated draft and dangling draft link fail closed")
        try reset()
        try await ownership.beginExclusiveAccess()
        do { try tweaks.delete(item); preconditionFailure("root exclusive ignored") } catch {}
        ownership.endExclusiveAccess()
        let tickets = try ids.map { try fence.ticket(for: $0) }
        try tweaks.delete(item)
        precondition(!fm.fileExists(atPath: source.path) && tweaks.items.map(\.id) == [independent.id])
        for i in 0..<2 {
            do { _ = try fence.begin(tickets[i]); preconditionFailure("queued ticket revived") } catch {}
        }
        let untouched = try fence.begin(tickets[2]); fence.end(untouched)
        let saved = try JSONDecoder().decode([IPATweak].self, from: bytes(tweakIndex))
        precondition(saved == [independent])
        try await ownership.beginExclusiveAccess(); ownership.endExclusiveAccess()
        print("PASS successful actual unlink/index isolation invalidates every owner generation, not unrelated projects; root rollback")
        // Unpublished/discard path has no references and remains deletable even
        // when unrelated projects are protected. Missing drafts are valid.
        try reset()
        for app in library.apps { try fm.removeItem(at: library.draftURL(app)) }
        for i in library.apps.indices {
            library.apps[i].projectPolicy = .init(isLocked: true, isArchived: true)
            try fence.setPolicy(library.apps[i].projectPolicy, for: ids[i]) { _ in }
        }
        try encode(library.apps, library.index)
        try tweaks.delete(item)
        precondition(!fm.fileExists(atPath: source.path))
        print("PASS unreferenced cancel/discard preserved without taking unrelated project leases")
        try reset()
        let storage = Storage()
        let row = MirsaStorageItem(url: source, name: "shared", size: 0, category: .tweaks)
        try fence.setPolicy(.init(isLocked: true), for: ids[1]) { _ in }
        library.apps[1].projectPolicy = .init(isLocked: true); try encode(library.apps, library.index)
        let before = bytes(tweakIndex)
        await storage.deleteSelected([row])
        precondition(fm.fileExists(atPath: source.path) && bytes(tweakIndex) == before)
        let rollback = try fence.begin(fence.ticket(for: ids[0]), exclusive: true); fence.end(rollback)
        try reset()
        let worker = try fence.begin(fence.ticket(for: ids[1]))
        await storage.deleteSelected([row])
        precondition(fm.fileExists(atPath: source.path)); fence.end(worker)
        try reset()
        try Data("corrupt".utf8).write(to: tweakIndex)
        await storage.deleteSelected([row])
        precondition(fm.fileExists(atPath: source.path) && bytes(tweakIndex) == Data("corrupt".utf8))
        try reset()
        try Data("corrupt".utf8).write(to: library.draftURL(library.apps[2]))
        await storage.deleteSelected([row])
        precondition(fm.fileExists(atPath: source.path))
        try reset()
        let stale = try fence.ticket(for: ids[0])
        await storage.deleteSelected([row])
        precondition(!fm.fileExists(atPath: source.path))
        let remaining = try JSONDecoder().decode([IPATweak].self, from: bytes(tweakIndex))
        precondition(remaining == [independent])
        do { _ = try fence.begin(stale); preconditionFailure("storage ticket revived") } catch {}
        try await ownership.beginExclusiveAccess(); ownership.endExclusiveAccess()
        print("PASS actual storage shared-source route: protected/active owners, rollback, corrupt tweak index/draft, unlink/prune and stale generation with real root/fence/resolver")

    }
}
'''
# Root count accessor is deliberately test-only instrumentation of the real class.
ownership = (apps / "PortableBackup43Ownership.swift").read_text()
ownership = ownership.replace("    static let shared = PortableBackup43Ownership()", "    static let shared = PortableBackup43Ownership()\n    var activeMutationCountForTesting: Int { mutations.count }")
with tempfile.TemporaryDirectory(prefix="mirsa62-tweak-delete-") as temp:
    main, binary = Path(temp)/"check.swift", Path(temp)/"check"
    owner = Path(temp)/"ownership.swift"; owner.write_text(ownership)
    main.write_text(schema + shim + test)
    runner = shlex.split(os.environ.get("SWIFT_RUNNER", ""))
    files = [apps/f for f in ["PersonalLibraryApp.swift", "PersonalProjectMutationFence.swift", "LocalFileServer43Core.swift", "MirsaStorageScanIO.swift"]]
    subprocess.run(runner + ["swiftc", "-parse-as-library", "-swift-version", "5"] + list(map(str,files)) + [str(owner), str(main), "-o", str(binary)], check=True, timeout=90)
    subprocess.run(runner + [str(binary)], check=True, timeout=30)
assert "items = IPATweakIdentity.deduplicated" not in tweaks
assert "items = items.map { byID[$0.id] ?? $0 }" in tweaks
print("PASS normalization preserves legacy UUID references; import-only unpublished duplicate cleanup remains separate")
