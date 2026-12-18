#!/usr/bin/env python3
"""Execute actual production attachment body and matching guards with real
root/project fences and isolated files. Merge/hash and UI stores are fixtures."""
from pathlib import Path
import os, shlex, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
apps = root / "ios-app/Apps"
source = (apps / "OpenInProjectAttachment.swift").read_text()
attach = source[source.index("    static func attach("):source.index("\n}\n\n/// Scene-independent")]
meta = (apps / "IPATweakImport.swift").read_text()
candidate = meta[meta.index("struct IPATweakImportCandidate:"):meta.index("\nstruct IPATweakImportChoice:")]
metadata = meta[meta.index("enum TweakBundleMetadata {"):]
shim = r'''
import Foundation
struct IPATweak: Sendable { var targetBundleIDs: [String]? }
struct PersonalProjectDraft: Codable, Equatable, Sendable {
    var bundleID: String
    var tweakIDs: [UUID] = []
}
extension Notification.Name { static let mirsaProjectAttached = Notification.Name("fixture.attached") }
@MainActor enum PersonalProjectDraftWriter {
    static var failure = false
    static func flushAll() throws {}
    static func flush(project: UUID) throws { if failure { throw CocoaError(.fileWriteNoPermission) } }
}
@MainActor final class PersonalAppsLibrary {
    static let shared = PersonalAppsLibrary()
    var apps: [PersonalLibraryApp] = []
    var loadError: String?
    var root = URL(fileURLWithPath: "/unused")
    let mutationFence = PersonalProjectMutationFence.shared
    func mutationTicket(for id: UUID) throws -> PersonalProjectMutationFence.Ticket {
        guard loadError == nil, apps.contains(where: { $0.id == id }) else {
            throw PersonalProjectMutationFence.AccessError.unavailable
        }
        return try mutationFence.ticket(for: id)
    }
    func draftURL(_ app: PersonalLibraryApp) -> URL { root.appendingPathComponent(app.id.uuidString + ".json") }
}
@MainActor final class IPATweakLibrary {
    static let shared = IPATweakLibrary()
    var items: [IPATweak] = []
}
@MainActor final class PersonalSigningOperation {
    static let shared = PersonalSigningOperation()
    var running = false
    var state: State?
    struct State { var projectID: UUID }
}
@MainActor final class HiddenAppsStore {
    static let shared = HiddenAppsStore()
    var hidden = false
    enum Namespace { case personal }
    func visible(_ apps: [PersonalLibraryApp], ns: Namespace, id: (PersonalLibraryApp) -> String) -> [PersonalLibraryApp] {
        hidden ? [] : apps
    }
}
final class HashGate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let mutex = NSLock()
    private var held = false
    func set(_ value: Bool) { mutex.lock(); held = value; mutex.unlock() }
    func run() {
        mutex.lock(); let shouldWait = held; mutex.unlock()
        if shouldWait { entered.signal(); release.wait() }
    }
}
@MainActor enum ProjectAttachmentStore {
    nonisolated static let gate = HashGate()
    nonisolated static let additionID = UUID()
    static func draft(_ app: PersonalLibraryApp) throws -> PersonalProjectDraft {
        try JSONDecoder().decode(PersonalProjectDraft.self, from: Data(contentsOf: PersonalAppsLibrary.shared.draftURL(app)))
    }
    nonisolated static func merge(_ draft: PersonalProjectDraft, additions: [IPATweak], items: [IPATweak]) throws -> PersonalProjectDraft {
        gate.run()
        var result = draft
        result.tweakIDs.append(additionID)
        return result
    }
''' + attach + r'''
}
@main struct Check {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let library = PersonalAppsLibrary.shared
        library.root = fm.temporaryDirectory.appendingPathComponent("auto-attachment62-" + UUID().uuidString)
        try fm.createDirectory(at: library.root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: library.root) }
        let ownership = PortableBackup43Ownership.shared
        try ownership.configureStartupRecovery {}
        let fence = library.mutationFence
        let app = PersonalLibraryApp(id: UUID(), name: "fixture", bundleID: "org.original", version: "1", signed: false, date: Date())
        library.apps = [app]
        try fence.replaceSnapshot([app.id: .init()])
        let url = library.draftURL(app)
        func write(_ bundle: String = "org.effective") throws {
            try JSONEncoder().encode(PersonalProjectDraft(bundleID: bundle)).write(to: url, options: .atomic)
        }
        let additions = [IPATweak(targetBundleIDs: ["org.effective"])]
        let ticket = try library.mutationTicket(for: app.id)
        func apply(_ metadata: [IPATweak] = additions, required: String? = "org.effective",
                   captured: PersonalProjectMutationFence.Ticket? = nil) async throws {
            try await ProjectAttachmentStore.attach(metadata, to: app, ticket: captured ?? ticket,
                                                     priority: .utility, requiredBundleID: required)
        }
        func rejects(_ work: () async throws -> Void) async throws {
            let before = try Data(contentsOf: url)
            do { try await work(); preconditionFailure("unexpected attachment") } catch {}
            precondition(try Data(contentsOf: url) == before, "denied write changed draft")
        }
        try write()
        try await apply()
        precondition(try ProjectAttachmentStore.draft(app).tweakIDs.count == 1)
        try write()
        try await rejects { try await apply(required: "org.original") }
        try await rejects { try await apply([IPATweak(targetBundleIDs: nil)]) }
        try await rejects { try await apply([IPATweak(targetBundleIDs: ["org.Effective"])]) }
        HiddenAppsStore.shared.hidden = true
        try await rejects { try await apply() }
        HiddenAppsStore.shared.hidden = false
        PersonalProjectDraftWriter.failure = true
        try await rejects { try await apply() }
        PersonalProjectDraftWriter.failure = false
        PersonalSigningOperation.shared.running = true
        PersonalSigningOperation.shared.state = .init(projectID: app.id)
        try await rejects { try await apply() }
        PersonalSigningOperation.shared.running = false
        // Manual attachment does not require invented metadata.
        try await apply([IPATweak(targetBundleIDs: nil)], required: nil)
        try write()
        // During real detached hashing the root+project remain owned. A changed
        // effective bundle or a newly hidden project cannot receive queued code.
        for hide in [false, true] {
            ProjectAttachmentStore.gate.set(true)
            let job = Task { try await apply() }
            let entered = await Task.detached {
                ProjectAttachmentStore.gate.entered.wait(timeout: .now() + 5) == .success
            }.value
            precondition(entered)
            do { _ = try fence.begin(ticket, exclusive: true); preconditionFailure("project lease lost") } catch {}
            do { try await ownership.beginExclusiveAccess(); preconditionFailure("root lease lost") } catch {}
            if hide { HiddenAppsStore.shared.hidden = true } else { try write("org.changed") }
            let expected = try Data(contentsOf: url)
            ProjectAttachmentStore.gate.set(false)
            ProjectAttachmentStore.gate.release.signal()
            do { try await job.value; preconditionFailure("changed target accepted") } catch {}
            precondition(try Data(contentsOf: url) == expected)
            HiddenAppsStore.shared.hidden = false
            try write()
        }
        try fence.setPolicy(.init(isLocked: true), for: app.id) { _ in }
        try fence.setPolicy(.init(), for: app.id) { _ in }
        try await rejects { try await apply(captured: ticket) }
        let fresh = try library.mutationTicket(for: app.id)
        try await apply(captured: fresh)
        let lease = try fence.begin(fresh, exclusive: true); fence.end(lease)
        print("PASS actual automatic attachment body: effective bundle/metadata exact match, manual fallback, hidden/signing/flush rejection, generation capture, revalidation after detached work, retained root/project leases and denied-write disk preservation")
    }
}
'''
# Swift preconditions cannot contain throwing autoclosures.
shim = shim.replace('precondition(try Data(contentsOf: url) == before, "denied write changed draft")', 'let after = try Data(contentsOf: url); precondition(after == before, "denied write changed draft")')
shim = shim.replace('precondition(try ProjectAttachmentStore.draft(app).tweakIDs.count == 1)', 'let updated = try ProjectAttachmentStore.draft(app); precondition(updated.tweakIDs.count == 1)')
shim = shim.replace('precondition(try Data(contentsOf: url) == expected)', 'let after = try Data(contentsOf: url); precondition(after == expected)')
with tempfile.TemporaryDirectory(prefix="auto-attachment62-") as tmp:
    path = Path(tmp)
    main, binary = path / "main.swift", path / "check"
    main.write_text("import Foundation\n" + candidate + "\n" + metadata + "\n" + shim)
    runner = shlex.split(os.environ.get("SWIFT_RUNNER", ""))
    files = ["PersonalLibraryApp.swift", "PersonalProjectMutationFence.swift", "PortableBackup43Ownership.swift", "LocalFileServer43Core.swift"]
    subprocess.run(runner + ["swiftc", "-parse-as-library", "-swift-version", "5"] +
                   [str(apps / f) for f in files] + [str(main), "-o", str(binary)], check=True, timeout=90)
    subprocess.run(runner + [str(binary)], check=True, timeout=30)
# Source wiring checks supplement, not replace, the actual body runtime above.
assert 'Button(OpenInAttachmentText.match) { start(automatic: true) }' in source
start = source[source.index("    private func start(automatic:"):]
assert start.index("capturedBundleIDs =") < start.index("try await tweaks.addFile")
assert start.index("tickets = try Dictionary") < start.index("try await tweaks.addFile")
assert "matchingTargets([item], captured: queued, bundleIDs: capturedBundleIDs)" in start
assert "HiddenAppsStore.shared.visible" in start
print("PASS automatic button uses real certificate attachment route with pre-await bundles/tickets; not native Apple UI proof")
