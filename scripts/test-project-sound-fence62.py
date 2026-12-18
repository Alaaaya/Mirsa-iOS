#!/usr/bin/env python3
"""Execute production sound operation acquisition/defer with the real project fence.
Sound codecs, UI and root ownership transport are substitutes, not native proof.
"""
from pathlib import Path
import os
import shlex
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
editor = (root / "ios-app/Apps/SigningSoundEditor.swift").read_text()
start = editor.index("    private var projectTicket:")
end = editor.index("    func load(", start)
actual = editor[start:end]
harness = r"""
import Foundation
@MainActor final class PortableBackup43Ownership {
    typealias MutationLease = UUID
    static let shared = PortableBackup43Ownership()
    var active = Set<UUID>()
    var blocked = false
    func beginMutation() throws -> UUID {
        if blocked { throw CocoaError(.fileWriteNoPermission) }
        let id = UUID(); active.insert(id); return id
    }
    func endMutation(_ id: UUID) { precondition(active.remove(id) != nil) }
}
@MainActor final class Sound {
    var task: Task<Void, Never>?
    var busy = false
    var message: String?
    var preparingOnlineVoice = false
    var revision = 0
    func stopVoicePreview() {}
    init(_ ticket: PersonalProjectMutationFence.Ticket?) { projectTicket = ticket }
""" + actual + r"""
}
@MainActor final class Gate {
    var continuation: CheckedContinuation<Void, Never>?
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func release() { continuation!.resume(); continuation = nil }
}
@main struct Check {
    @MainActor static func rejects(_ expected: PersonalProjectMutationFence.AccessError, _ work: () throws -> Void) {
        do { try work(); preconditionFailure("must reject") }
        catch let error as PersonalProjectMutationFence.AccessError { precondition(error == expected) }
        catch { preconditionFailure("unexpected error") }
    }
    @MainActor static func main() async throws {
        let fence = PersonalProjectMutationFence.shared
        let root = PortableBackup43Ownership.shared
        let one = UUID(), missing = UUID(), other = UUID()
        try fence.replaceSnapshot([one: .init(), other: .init()])
        let ticket = try fence.ticket(for: one)
        let gate = Gate(), sound = Sound(ticket)
        var ran = false
        sound.perform { ran = true; await gate.wait() }
        precondition(sound.busy && root.active.count == 1)
        while gate.continuation == nil { await Task.yield() }
        precondition(ran)
        rejects(.busy) { try fence.setPolicy(.init(isLocked: true), for: one) { _ in } }
        rejects(.busy) { try fence.setPolicy(.init(isArchived: true), for: one) { _ in } }
        rejects(.busy) { _ = try fence.begin(ticket, exclusive: true) }
        rejects(.busy) { try fence.replaceSnapshot([:]) }
        let unrelated = try fence.begin(fence.ticket(for: other)); fence.end(unrelated)
        sound.task?.cancel()
        precondition(sound.busy && root.active.count == 1)
        rejects(.busy) { try fence.setPolicy(.init(isLocked: true), for: one) { _ in } }
        gate.release(); await sound.task?.value
        precondition(!sound.busy && root.active.isEmpty && sound.revision == 0)
        try fence.setPolicy(.init(isLocked: true), for: one) { _ in }
        let locked = Sound(ticket)
        locked.perform { preconditionFailure("locked worker must not execute") }
        precondition(!locked.busy && locked.message != nil && root.active.isEmpty)
        try fence.setPolicy(.init(), for: one) { _ in }
        let stale = Sound(ticket)
        stale.perform { preconditionFailure("old generation must not execute") }
        precondition(!stale.busy && stale.message != nil)
        let fresh = try fence.ticket(for: one)
        root.blocked = true
        let rollback = Sound(fresh)
        rollback.perform { preconditionFailure("root ownership must reject") }
        precondition(!rollback.busy && root.active.isEmpty)
        let exclusive = try fence.begin(fresh, exclusive: true); fence.end(exclusive)
        root.blocked = false
        let throwsWork = Sound(fresh)
        throwsWork.perform { throw CocoaError(.fileReadCorruptFile) }
        await throwsWork.task?.value
        precondition(!throwsWork.busy && throwsWork.message != nil && root.active.isEmpty)
        try fence.setPolicy(.init(isArchived: true), for: one) { _ in }
        let archived = Sound(fresh)
        archived.perform { preconditionFailure("archived worker must not execute") }
        precondition(!archived.busy && archived.message != nil)
        rejects(.unavailable) { _ = try fence.ticket(for: missing) }
        let pending = Sound(nil)
        pending.perform { precondition(root.active.count == 1) }
        await pending.task?.value
        precondition(pending.revision == 1 && root.active.isEmpty)
        print("PASS actual sound perform: async/cancel lifetime, transition/delete/restore exclusion, stale/locked/archive denial, root rollback, thrown work cleanup and nonproject separation")
    }
}
"""
runner = shlex.split(os.environ.get("SWIFT_RUNNER", ""))
with tempfile.TemporaryDirectory(prefix="mirsa62-sound-fence-") as temp:
    main, binary = Path(temp) / "check.swift", Path(temp) / "check"
    main.write_text(harness)
    production = [root / "ios-app/Apps" / name for name in
                  ["PersonalLibraryApp.swift", "PersonalProjectMutationFence.swift"]]
    subprocess.run(runner + ["swiftc", "-parse-as-library", "-swift-version", "5"] +
                   list(map(str, production)) + [str(main), "-o", str(binary)], check=True, timeout=90)
    subprocess.run(runner + [str(binary)], check=True, timeout=30)

view = (root / "ios-app/Apps/PersonalProjectDetailView.swift").read_text()
assert "projectTicket: soundProjectTicket" in view
assert "soundProjectTicket = try library.mutationTicket(for: app.id); showSounds = true" in view
assert "let lease = try? library.mutationFence.begin(soundProjectTicket)" in view
assert editor.count("let mutation = try beginMutation()") == 2
assert "defer { endMutation(mutation); busy = false" in editor
assert "try Task.checkCancellation()\n        onSave(recipe)" in editor
assert "model.load(ipa, recipe: recipe, projectTicket: projectTicket, onSave: onSave)" in editor
photo = view[view.index(".onChange(of: iconPhoto)"):view.index(".sheet(isPresented: $pickingEntitlements)")]
assert photo.index("guard let iconInputTicket") < photo.index("projectLease = try library.mutationFence.begin(iconInputTicket)") < photo.index("Task {")
assert "case .iconPhoto: iconInputTicket = ticket; pickingIconPhoto = true" in view
assert "Button { openProjectInput(.iconPhoto) }" in view
assert "catch { library.mutationFence.end(projectLease); throw error }" in photo
assert "selection.loadTransferable" in photo and "library.mutationFence.end(projectLease)" in photo
print("PASS sound sheet and photo source wiring (not native UI evidence)")
