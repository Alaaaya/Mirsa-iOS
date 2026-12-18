#!/usr/bin/env python3
"""Run actual library policy/persist + draft writer with real ownership/fence.
SwiftUI registration and rendering are doubles; this is not Apple/device proof.
"""
from pathlib import Path
import os, shlex, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
hub = (root / "ios-app/Apps/PersonalAppsHub.swift").read_text()
access = hub[hub.index("    func mutationTicket("):hub.index("    /// Policy is durable")]
policy = hub[hub.index("    func setPolicy("):hub.index("    func url(")]
delete = hub[hub.index("    func delete("):hub.index("    /// Cached icon.")]
persist = hub[hub.index("    private func persist("):hub.index("    /// Stamps")]
performance = (root / "ios-app/Apps/PersonalProjectPerformance.swift").read_text()
writer = performance[performance.index("@MainActor\nfinal class PersonalProjectDraftWriter"):performance.index("/// UI metadata only.")]
shim = r'''
import Foundation
protocol ObservableObject {}
final class NSHashTable<T: AnyObject> {
    final class Weak { weak var value: T?; init(_ value: T) { self.value = value } }
    var values: [Weak] = []
    static func weakObjects() -> NSHashTable<T> { NSHashTable<T>() }
    func add(_ value: T) { values.append(Weak(value)) }
    var allObjects: [T] { values.compactMap { $0.value } }
}
struct PersonalProjectDraft: Codable { var name = "" }
enum SideloadError: Error { case message(String) }
func personalText(_ a: String, _ b: String) -> String { a }
enum RuntimeOriginalIPA {
    static func manifest(for url: URL) -> URL { url.appendingPathExtension("manifest.json") }
}
final class IconCache {
    func removeObject(forKey: NSString) {}
}
@MainActor final class Library {
    var apps: [PersonalLibraryApp]
    var loadError: String?
    var index: URL
    let iconCache = IconCache()
    func url(_ app: PersonalLibraryApp) -> URL { index.deletingLastPathComponent().appendingPathComponent(app.filename) }
    func iconURL(_ app: PersonalLibraryApp) -> URL { url(app).appendingPathExtension("png") }
    func draftURL(_ app: PersonalLibraryApp) -> URL { url(app).appendingPathExtension("draft.json") }
    let mutationFence = PersonalProjectMutationFence.shared
    init(apps: [PersonalLibraryApp], index: URL) { self.apps = apps; self.index = index }
''' + access + policy + persist + delete + "\n}\n" + writer
test = r'''
@main struct Check {
    @MainActor static func main() async throws {
        let root = PortableBackup43Ownership.shared
        try root.configureStartupRecovery {}
        let fence = PersonalProjectMutationFence.shared
        let one = UUID(), two = UUID()
        let apps = [one, two].map {
            PersonalLibraryApp(id: $0, name: $0.uuidString, bundleID: "org.test", version: "1", signed: false, date: Date(timeIntervalSince1970: 1))
        }
        try fence.replaceSnapshot([one: .init(), two: .init()])
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let index = temp.appendingPathComponent("library.json")
        let library = Library(apps: apps, index: index)
        try JSONEncoder().encode(apps).write(to: index)
        var writes: [String] = []
        let writer = PersonalProjectDraftWriter(delay: 60_000_000_000) { data, _ in
            writes.append(try JSONDecoder().decode(PersonalProjectDraft.self, from: data).name)
        }
        var failOther = true
        let unrelated = PersonalProjectDraftWriter(delay: 60_000_000_000) { _, _ in
            if failOther { throw CocoaError(.fileWriteNoPermission) }
        }
        let target = temp.appendingPathComponent("draft.json")
        precondition(writer.schedule(.init(name: "before lock"), to: target, project: one))
        precondition(unrelated.schedule(.init(name: "unrelated"), to: target, project: two))
        let old = try fence.ticket(for: one)
        try library.setLocked(true, for: one)
        precondition(writes == ["before lock"])
        precondition(library.apps[0].projectPolicy.isLocked && library.apps[1] == apps[1])
        let disk = try JSONDecoder().decode([PersonalLibraryApp].self, from: Data(contentsOf: index))
        precondition(disk == library.apps && disk[0].date == apps[0].date && disk[0].lastSignedAt == apps[0].lastSignedAt)
        do { _ = try fence.begin(old); preconditionFailure("queued ticket revived") }
        catch PersonalProjectMutationFence.AccessError.stale {}
        try library.setPolicy(.init(), for: one)
        let worker = try fence.begin(fence.ticket(for: one))
        do { try library.setPolicy(.init(isArchived: true), for: one); preconditionFailure("active worker ignored") }
        catch PersonalProjectMutationFence.AccessError.busy {}
        fence.end(worker)
        precondition(!library.apps[0].projectPolicy.isArchived)
        // Failed index persistence must not publish metadata, generation or root leaks.
        let previous = try Data(contentsOf: index)
        library.index = temp
        let before = try fence.ticket(for: one)
        do { try library.setPolicy(.init(isArchived: true), for: one); preconditionFailure("disk error ignored") }
        catch {}
        let valid = try fence.begin(before); fence.end(valid)
        precondition(!library.apps[0].projectPolicy.isArchived)
        precondition(tryData(index) == previous)
        library.index = index
        var failOwn = true
        let ownFailure = PersonalProjectDraftWriter(delay: 60_000_000_000) { _, _ in
            if failOwn { throw CocoaError(.fileWriteNoPermission) }
        }
        precondition(ownFailure.schedule(.init(name: "retry before archive"), to: target, project: one))
        do { try library.setPolicy(.init(isArchived: true), for: one); preconditionFailure("draft flush failure ignored") }
        catch {}
        precondition(tryData(index) == previous && !library.apps[0].projectPolicy.isArchived)
        failOwn = false
        try library.setPolicy(.init(isLocked: true, isArchived: true), for: one)
        let both = library.apps[0].projectPolicy
        precondition(both.isLocked && both.isArchived)
        // Restoring from archive preserves the independent lock bit.
        try library.setArchived(false, for: one)
        precondition(library.apps[0].projectPolicy.isLocked && !library.apps[0].projectPolicy.isArchived)
        try library.setArchived(true, for: one)
        try library.setLocked(false, for: one)
        precondition(!library.apps[0].projectPolicy.isLocked && library.apps[0].projectPolicy.isArchived)
        try library.setArchived(false, for: one)
        try library.setPolicy(.init(), for: one)
        failOther = false
        try PersonalProjectDraftWriter.flushAll()
        try await root.beginExclusiveAccess()
        do { try library.setPolicy(.init(isLocked: true), for: one); preconditionFailure("exclusive root ignored") }
        catch PortableBackup43Ownership.OwnershipError.busy {}
        root.endExclusiveAccess()
        try await root.beginExclusiveAccess()
        root.endExclusiveAccess()
        // Execute the production delete body against real temporary files.
        // Paths/icon cache are fixture doubles; ownership, policy and writer are real.
        let candidate = library.apps.first { $0.id == one }!
        let files = [library.url(candidate), RuntimeOriginalIPA.manifest(for: library.url(candidate)),
                     library.iconURL(candidate), library.draftURL(candidate)]
        for file in files { try Data("keep".utf8).write(to: file) }
        let unrelatedFile = library.url(apps[1])
        try Data("unrelated".utf8).write(to: unrelatedFile)
        func preserved() -> Bool {
            files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } &&
            library.apps.contains { $0.id == one } &&
            FileManager.default.fileExists(atPath: unrelatedFile.path)
        }
        for policy in [PersonalProjectPolicy(isLocked: true), .init(isArchived: true),
                       .init(isLocked: true, isArchived: true)] {
            try library.setPolicy(policy, for: one)
            let before = tryData(index)
            do { try library.delete(candidate); preconditionFailure("protected project deleted") }
            catch {}
            precondition(preserved() && tryData(index) == before)
            try library.setPolicy(.init(), for: one)
        }
        let active = try fence.begin(fence.ticket(for: one))
        do { try library.delete(candidate); preconditionFailure("active worker deleted") }
        catch PersonalProjectMutationFence.AccessError.busy {}
        precondition(preserved())
        fence.end(active)
        try await root.beginExclusiveAccess()
        do { try library.delete(candidate); preconditionFailure("exclusive root deleted") }
        catch PortableBackup43Ownership.OwnershipError.busy {}
        precondition(preserved())
        root.endExclusiveAccess()
        let queued = try fence.ticket(for: one)
        try library.delete(candidate)
        precondition(!library.apps.contains { $0.id == one })
        precondition(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        precondition(tryData(unrelatedFile) == Data("unrelated".utf8))
        let afterDelete = try JSONDecoder().decode([PersonalLibraryApp].self, from: tryData(index))
        precondition(afterDelete == library.apps && afterDelete.map(\.id) == [two])
        do { _ = try fence.begin(queued); preconditionFailure("deleted project ticket revived") }
        catch {}
        try await root.beginExclusiveAccess()
        root.endExclusiveAccess()
        print("PASS production delete body: lock/archive/both, active-worker/root exclusion, real-file preservation/removal, index isolation, queued-generation invalidation, no root lease leaks")
        library.loadError = "unavailable"
        do { try library.setPolicy(.init(isLocked: true), for: two); preconditionFailure("load error ignored") }
        catch PersonalProjectMutationFence.AccessError.unavailable {}
        print("PASS actual library policy/persist + writer + root: targeted pending flush, durable metadata, independent lock/archive, active-worker/exclusive-root denial, I/O/flush rollback, preserved generations on failure, no lease leaks")
    }
    static func tryData(_ url: URL) -> Data { try! Data(contentsOf: url) }
}
'''
with tempfile.TemporaryDirectory(prefix="mirsa62-library-policy-") as temp:
    main, binary = Path(temp) / "check.swift", Path(temp) / "check"
    main.write_text(shim + test)
    runner = shlex.split(os.environ.get("SWIFT_RUNNER", ""))
    files = ["PersonalLibraryApp.swift", "PersonalProjectMutationFence.swift", "PortableBackup43Ownership.swift", "LocalFileServer43Core.swift"]
    subprocess.run(runner + ["swiftc", "-parse-as-library", "-swift-version", "5"] +
                   [str(root / "ios-app/Apps" / f) for f in files] + [str(main), "-o", str(binary)], check=True, timeout=90)
    subprocess.run(runner + [str(binary)], check=True, timeout=30)
attachment = (root / "ios-app/Apps/OpenInProjectAttachment.swift").read_text()
start = attachment[attachment.index("    private func start(automatic:"):]
assert start.index("tickets = try Dictionary") < start.index("operation = Task {") < start.index("try await tweaks.addFile")
assert "guard let ticket = tickets[app.id]" in start
assert "Target(app: app, ticket: ticket)" in start
assert "guard ticket == currentTicket else" in attachment
assert "let projectLease = try library.mutationFence.begin(ticket)" in attachment
print("PASS attachment pre-intake capture and exact-project generation wiring (not native UI proof)")

# These checks only bind tested policies to native affordances. Rendering,
# accessibility interaction and SDK typechecking still require Apple CI/device.
home = (root / "ios-app/Apps/PersonalAppsHome.swift").read_text()
detail = (root / "ios-app/Apps/PersonalProjectDetailView.swift").read_text()
assert "library.apps.filter { !$0.projectPolicy.isArchived }" in hub
assert 'PersonalArchivedProjectsView(hiddenStore: hiddenStore)' in hub
archive = hub[hub.index("private struct PersonalArchivedProjectsView"):]
assert "hiddenStore.visible(library.apps.filter { $0.projectPolicy.isArchived }" in archive
assert "try library.setArchived(false, for: app.id)" in archive
assert "hidden.unhide" not in archive and "MirsaVersionArchive" not in archive
assert hub.count(".disabled(!app.projectPolicy.allowsMutation)") >= 3
assert "apps.filter { $0.projectPolicy.allowsMutation }" in home
assert "private var projectEditable: Bool { projectPolicy?.allowsMutation == true }" in detail
for card in ["appCard", "outputCard", "tweaksCard", "settingsCard", "depsCard", "certificateCard"]:
    assert card + ".disabled(!projectEditable)" in detail
assert "MirsaVersionArchiveSection(bundleID: app.bundleID)" in detail
assert ".onChange(of: projectPolicy) { _ in reloadRestoredDraft() }" in detail
assert ".disabled(configBusy || (!projectEditable && !(signing.running" in detail
print("PASS native lock/archive affordance wiring, PIN/history independence and read-only binding checks (not rendered UI proof)")
