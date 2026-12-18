#!/usr/bin/env python3
"""Compile actual editor writeback/binding/intake bodies with the real fence.
SwiftUI storage, root ownership and draft payload are doubles, not native UI proof.
"""
from pathlib import Path
import os, shlex, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
view = (root / "ios-app/Apps/PersonalProjectDetailView.swift").read_text()
actual = view[view.index("    private var draft:"):view.index("    @AppStorage")]
input_guard = view[view.index("    private func withProjectInput("):view.index("    private var configOnly:")]
callback = view[view.index("                // Capture BEFORE intake."):view.index("\n            }\n        }\n        .sheet(item: $tweaks.pendingImport")]
source = r'''
import Foundation
@propertyWrapper struct Box<Value> {
    final class Storage { var value: Value; init(_ value: Value) { self.value = value } }
    let storage: Storage
    init(wrappedValue: Value) { storage = Storage(wrappedValue) }
    var wrappedValue: Value { get { storage.value } nonmutating set { storage.value = newValue } }
}
struct Binding<Value> {
    let get: () -> Value
    let set: (Value) -> Void
    init(get: @escaping () -> Value, set: @escaping (Value) -> Void) { self.get = get; self.set = set }
    var wrappedValue: Value { get { get() } nonmutating set { set(newValue) } }
}
struct PersonalProjectDraft: Equatable {
    var name = "baseline"
    var iconPNG: Data?
    var fileSharing = false
    var tweakIDs: [UUID] = []
}
@MainActor final class PortableBackup43Ownership {
    static let shared = PortableBackup43Ownership()
    var blocked = false
    var active = Set<UUID>()
    func beginMutation() throws -> UUID {
        if blocked { throw CocoaError(.fileWriteNoPermission) }
        let id = UUID(); active.insert(id); return id
    }
    func endMutation(_ lease: UUID) { precondition(active.remove(lease) != nil) }
}
@MainActor final class Library {
    let mutationFence = PersonalProjectMutationFence.shared
    func mutationTicket(for id: UUID) throws -> PersonalProjectMutationFence.Ticket { try mutationFence.ticket(for: id) }
}
struct App { let id: UUID }
struct Imported { let id = UUID() }
@MainActor final class Intake {
    var callback: ((Result<Imported, Error>) -> Void)?
    func beginImport(_ url: URL, library: Int, completion: @escaping (Result<Imported, Error>) -> Void) { callback = completion }
}
@MainActor struct Editor {
    @Box var storedDraft = PersonalProjectDraft()
    @Box var draftTicket: PersonalProjectMutationFence.Ticket?
    @Box var tweakInputTicket: PersonalProjectMutationFence.Ticket?
    @Box var message: String?
    @Box var scans = 0
    let library = Library()
    let tweaks = 0
    let intake = Intake()
    let app: App
''' + actual.replace("    private var draft:", "    var draft:").replace("    private func draftBinding", "    func draftBinding") + r'''
''' + input_guard + r'''
    func validateInput(_ ticket: PersonalProjectMutationFence.Ticket?, _ work: () throws -> Void) throws {
        try withProjectInput(ticket, work)
    }
    func maybeLoadTargets() { scans += 1 }
    func importURL(_ url: URL) {
''' + callback + r'''
    }
}
@main struct Check {
    @MainActor static func main() throws {
        let fence = PersonalProjectMutationFence.shared
        let root = PortableBackup43Ownership.shared
        let id = UUID()
        try fence.replaceSnapshot([id: .init()])
        let editor = Editor(app: App(id: id))
        editor.draftTicket = try fence.ticket(for: id)
        editor.draft.name = "allowed"
        precondition(editor.draft.name == "allowed")
        let name = editor.draftBinding(\.name)
        name.wrappedValue = "binding"
        precondition(editor.draft.name == "binding")
        editor.draftBinding(\.fileSharing).wrappedValue = true
        precondition(editor.draft.fileSharing)
        editor.draft.iconPNG = Data([1, 2, 3])
        precondition(editor.draft.iconPNG == Data([1, 2, 3]))
        root.blocked = true
        name.wrappedValue = "must not remain in memory"
        editor.draft.iconPNG = nil
        precondition(editor.draft.name == "binding" && editor.draft.iconPNG != nil)
        precondition(root.active.isEmpty)
        let rolledBack = try fence.begin(fence.ticket(for: id), exclusive: true)
        fence.end(rolledBack)
        root.blocked = false
        let baseline = editor.draft
        try fence.setPolicy(.init(isLocked: true), for: id) { _ in }
        name.wrappedValue = "locked"
        precondition(editor.draft == baseline)
        try fence.setPolicy(.init(), for: id) { _ in }
        name.wrappedValue = "stale after unlock"
        precondition(editor.draft == baseline)
        editor.draftTicket = try fence.ticket(for: id)
        name.wrappedValue = "fresh"
        precondition(editor.draft.name == "fresh")
        try fence.setPolicy(.init(isArchived: true), for: id) { _ in }
        editor.draft.fileSharing = false
        precondition(editor.draft.fileSharing)
        // Read-only disk baselines bypass setters and never mint writable tickets.
        editor.storedDraft = PersonalProjectDraft(name: "disk")
        editor.draftTicket = nil
        editor.draft.name = "unavailable"
        precondition(editor.draft.name == "disk")
        try fence.setPolicy(.init(), for: id) { _ in }
        editor.draftTicket = try fence.ticket(for: id)
        let exclusive = try fence.begin(fence.ticket(for: id), exclusive: true)
        editor.draft.name = "exclusive conflict"
        precondition(editor.draft.name == "disk")
        fence.end(exclusive)
        // Compile and execute the exact asynchronous intake callback body.
        let url = URL(fileURLWithPath: "/unused.zip")
        editor.tweakInputTicket = editor.draftTicket
        editor.importURL(url)
        let old = editor.intake.callback!
        try fence.setPolicy(.init(isLocked: true), for: id) { _ in }
        try fence.setPolicy(.init(), for: id) { _ in }
        // Even refreshing this editor cannot revive the original callback ticket.
        editor.draftTicket = try fence.ticket(for: id)
        old(.success(Imported()))
        precondition(editor.draft.tweakIDs.isEmpty && editor.scans == 0)
        // A delayed picker cannot use a refreshed editor baseline after lock/unlock.
        editor.intake.callback = nil
        editor.importURL(url)
        precondition(editor.intake.callback == nil)
        editor.tweakInputTicket = editor.draftTicket
        editor.importURL(url)
        let imported = Imported()
        editor.intake.callback!(.success(imported))
        precondition(editor.draft.tweakIDs == [imported.id] && editor.scans == 1)
        editor.intake.callback!(.success(imported))
        precondition(editor.draft.tweakIDs == [imported.id] && editor.scans == 1)
        editor.importURL(url)
        root.blocked = true
        editor.intake.callback!(.success(Imported()))
        precondition(editor.draft.tweakIDs == [imported.id] && editor.scans == 1)
        root.blocked = false
        precondition(root.active.isEmpty)
        // The exact shared icon/file-entitlements guard also retains both real
        // project and root ownership through its callback, including failure.
        var invoked = false
        do { try editor.validateInput(nil) { invoked = true }; preconditionFailure("missing input ticket") } catch {}
        let picker = try fence.ticket(for: id)
        try editor.validateInput(picker) {
            invoked = true
            precondition(root.active.count == 1)
            do { try fence.setPolicy(.init(isLocked: true), for: id) { _ in }; preconditionFailure("input lease lost") }
            catch PersonalProjectMutationFence.AccessError.busy {}
        }
        precondition(invoked && root.active.isEmpty)
        do { try editor.validateInput(picker) { throw CocoaError(.fileReadCorruptFile) }; preconditionFailure("input failure swallowed") } catch {}
        precondition(root.active.isEmpty)
        root.blocked = true
        invoked = false
        do { try editor.validateInput(picker) { invoked = true }; preconditionFailure("root input exclusion") } catch {}
        root.blocked = false
        precondition(!invoked && root.active.isEmpty)
        try fence.setPolicy(.init(isArchived: true), for: id) { _ in }
        try fence.setPolicy(.init(), for: id) { _ in }
        do { try editor.validateInput(picker) { invoked = true }; preconditionFailure("stale input revived") } catch {}
        precondition(!invoked)
        try fence.setPolicy(.init(isLocked: true), for: id) { _ in }
        print("PASS actual editor writeback/bindings and captured intake callback: no denied in-memory edits, stale/locked/archive/exclusive/root rejection, rollback, read-only baselines, duplicate-safe attachment")
    }
}
'''
with tempfile.TemporaryDirectory(prefix="mirsa62-detail-draft-") as temp:
    main, binary = Path(temp) / "check.swift", Path(temp) / "check"
    main.write_text(source)
    runner = shlex.split(os.environ.get("SWIFT_RUNNER", ""))
    subprocess.run(runner + ["swiftc", "-parse-as-library", "-swift-version", "5"] +
                   [str(root / "ios-app/Apps" / name) for name in
                    ["PersonalLibraryApp.swift", "PersonalProjectMutationFence.swift"]] +
                   [str(main), "-o", str(binary)], check=True, timeout=90)
    subprocess.run(runner + [str(binary)], check=True, timeout=30)

assert "$draft." not in view, "all ordinary field bindings must use gated writeback"
assert "draft = restored" not in view and "draft = d; loaded = true" not in view
assert "restoredDraftBaseline = d" in view and "storedDraft = d; loaded = true" in view
assert "restoredDraftBaseline = attached" in view and "storedDraft = attached" in view
assert "guard let draftTicket,\n                      let projectLease = try? library.mutationFence.begin(draftTicket)" in view
assert "[ticket = bundleProjectTicket]" in view
assert "if let result { bundleProjectTicket = ticket; bundleManager = result }" in view
print("PASS editor baseline/overlay/all-field source wiring (not native UI evidence)")

for action in ["iconPhoto", "iconFile", "tweak", "entitlements"]:
    assert "openProjectInput(." + action + ")" in view
assert "try withProjectInput(iconInputTicket)" in view
assert "try withProjectInput(entitlementsInputTicket)" in view
assert "projectLease = try library.mutationFence.begin(iconInputTicket)" in view
assert "ticket = original" in callback and "try library.mutationTicket" not in callback
print("PASS original-generation picker callback guards, including stale provider selection before intake")
