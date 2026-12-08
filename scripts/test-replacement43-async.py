#!/usr/bin/env python3
"""Execute production discovery/selection gate under deterministic async races."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
test = r'''
import Foundation
func tr(_ en: String, _ ar: String, ckb: String, kmr: String) -> String { en }
func personalText(_ en: String, _ ar: String) -> String { en }
actor Latch {
    var continuation: CheckedContinuation<Void, Never>?
    var released = false
    func wait() async { if released { return }; await withCheckedContinuation { continuation = $0 } }
    func release() { released = true; continuation?.resume(); continuation = nil }
}
@MainActor final class UI {
    var gate = OriginalReplacementDiscovery()
    var current: OriginalReplacementDiscovery.Context?
    var staging: [String: OriginalPluginReplacement] = [:]
    func publish(_ snapshot: OriginalReplacementDiscovery.Snapshot, after latch: Latch) async -> Bool {
        await latch.wait()
        guard !Task.isCancelled else { return false }
        return gate.finish(snapshot, current: current)
    }
    func select(_ record: OriginalPluginReplacement, snapshot: OriginalReplacementDiscovery.Snapshot,
                after latch: Latch) async -> Bool {
        await latch.wait()
        guard !Task.isCancelled, gate.selectable(record, snapshot: snapshot, current: current) else { return false }
        do { try OriginalReplacementDiscovery.checkSelection(snapshot, hash: fileHash) }
        catch { return false }
        guard gate.selectable(record, snapshot: snapshot, current: current) else { return false }
        staging[snapshot.ticket.context.componentID] = record
        return true
    }
}
func fileHash(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
func put(_ s: String, _ url: URL) throws { try Data(s.utf8).write(to: url) }
func rejected(_ body: () throws -> Void) { do { try body(); fatalError("expected rejection") } catch {} }
@main struct Main {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ipa = root.appendingPathComponent("source.ipa"), source = root.appendingPathComponent("Original.dylib")
        try put("ipa-one", ipa); try put("source-one", source)
        let record = OriginalPluginReplacement(owner: "Main", loadPath: "@rpath/Original.dylib",
            bundledPath: "Frameworks/Original.dylib", originalSha256: "old", sourceSha256: "source-one")
        let context = OriginalReplacementDiscovery.Context(projectID: UUID(), revision: "revision-one",
            projectURL: ipa, componentID: "chosen", sourceURL: source)
        let ui = UI(); ui.current = context
        ui.staging["unrelated"] = record
        let ticket = ui.gate.begin(context)
        let snapshot = try OriginalReplacementDiscovery.discover(ticket, hash: fileHash, scan: { [record] })
        let latch = Latch()
        let oldCompletion = Task { await ui.publish(snapshot, after: latch) }
        // New request in same draft invalidates an old completion even with identical context.
        let newest = ui.gate.begin(context)
        await latch.release()
        let oldAccepted = await oldCompletion.value
        precondition(!oldAccepted && ui.gate.pending == newest)
        precondition(ui.staging["unrelated"] == record)
        let fresh = try OriginalReplacementDiscovery.discover(newest, hash: fileHash, scan: { [record] })
        precondition(ui.gate.finish(fresh, current: context))
        // Draft revisions, project identity, source URLs and project URLs all bind the result.
        for field in 0..<5 {
            var changed = context
            switch field {
            case 0: changed.revision = "revision-two"
            case 1: changed.projectID = UUID()
            case 2: changed.sourceURL.appendPathExtension("changed")
            case 3: changed.projectURL.appendPathExtension("changed")
            default: changed.componentID = "other"
            }
            precondition(!ui.gate.selectable(record, snapshot: fresh, current: changed))
            let token = ui.gate.begin(context)
            let result = try OriginalReplacementDiscovery.discover(token, hash: fileHash, scan: { [record] })
            let hold = Latch()
            let completion = Task { await ui.publish(result, after: hold) }
            ui.current = changed
            await hold.release()
            let accepted = await completion.value
            precondition(!accepted)
            ui.current = context
        }
        // A disappearing view invalidates the pending ticket; cancelled tasks cannot publish.
        let gone = ui.gate.begin(context)
        let goneResult = try OriginalReplacementDiscovery.discover(gone, hash: fileHash, scan: { [record] })
        let pause = Latch()
        let task = Task { await ui.publish(goneResult, after: pause) }
        task.cancel(); ui.gate.invalidate()
        await pause.release()
        let acceptedGone = await task.value
        precondition(!acceptedGone && ui.gate.completed == nil)
        // Same-path source edits during discovery are rejected even without a revision event.
        rejected {
            _ = try OriginalReplacementDiscovery.discover(gone, hash: fileHash) {
                try put("source-two", source); return [record]
            }
        }
        try put("source-one", source)
        rejected {
            _ = try OriginalReplacementDiscovery.discover(gone, hash: fileHash) {
                try put("ipa-two", ipa); return [record]
            }
        }
        try put("ipa-one", ipa)
        // Cancellation is checked in the actual worker after scanning.
        let cancelLatch = Latch()
        let cancelled = Task.detached {
            await cancelLatch.wait()
            return try OriginalReplacementDiscovery.discover(gone, hash: fileHash, scan: { [record] })
        }
        cancelled.cancel(); await cancelLatch.release()
        do { _ = try await cancelled.value; fatalError("cancelled discovery accepted") } catch is CancellationError {}
        // Recheck fingerprints at selection, not only when publishing discovery.
        let selectionTicket = ui.gate.begin(context)
        let selected = try OriginalReplacementDiscovery.discover(selectionTicket, hash: fileHash, scan: { [record] })
        precondition(ui.gate.finish(selected, current: context))
        let selectHold = Latch()
        let selecting = Task { await ui.select(record, snapshot: selected, after: selectHold) }
        try put("source-two", source)
        await selectHold.release()
        let acceptedChanged = await selecting.value
        precondition(!acceptedChanged && ui.staging["chosen"] == nil)
        try put("source-one", source)
        let changedIPA = Latch()
        let selectingIPA = Task { await ui.select(record, snapshot: selected, after: changedIPA) }
        try put("ipa-two", ipa); await changedIPA.release()
        let acceptedIPA = await selectingIPA.value
        precondition(!acceptedIPA)
        try put("ipa-one", ipa)
        let revisionHold = Latch()
        let staleSelection = Task { await ui.select(record, snapshot: selected, after: revisionHold) }
        ui.current?.revision = "changed-during-selection"
        await revisionHold.release()
        let acceptedRevision = await staleSelection.value
        precondition(!acceptedRevision)
        ui.current = context
        let disappearHold = Latch()
        let cancelledSelection = Task { await ui.select(record, snapshot: selected, after: disappearHold) }
        cancelledSelection.cancel(); ui.gate.invalidate(); await disappearHold.release()
        let acceptedCancellation = await cancelledSelection.value
        precondition(!acceptedCancellation && ui.staging["unrelated"] == record && ui.staging["chosen"] == nil)
        let finalTicket = ui.gate.begin(context)
        let finalSnapshot = try OriginalReplacementDiscovery.discover(finalTicket, hash: fileHash, scan: { [record] })
        precondition(ui.gate.finish(finalSnapshot, current: context))
        let success = Latch(); await success.release()
        let selectedOK = await ui.select(record, snapshot: finalSnapshot, after: success)
        precondition(selectedOK && ui.staging["chosen"] == record && ui.staging["unrelated"] == record)
        ui.gate.invalidate()
        precondition(ui.staging.count == 2)
        print("Production async discovery/selection races passed")
    }
}
'''
with tempfile.TemporaryDirectory() as directory:
    main = Path(directory)/"main.swift"
    main.write_text(test)
    binary = Path(directory)/"runtime"
    subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5","-parse-as-library",
                    str(root/"ios-app/Apps/InjectionMethod.swift"),str(main),"-o",str(binary)],check=True)
    subprocess.run([str(binary)],check=True)
ui = (root/"ios-app/Apps/PersonalProjectDetailView.swift").read_text()
handler = ui.split(".onDisappear {", 1)[1].split("\n", 1)[0]
assert "cancelPreflight();" in handler and "cancelReplacementDiscovery();" in handler
assert ".onChange(of: draft) { _ in\n            cancelReplacementDiscovery()" in ui
assert ".onChange(of: app.id)" in ui and ".onChange(of: library.url(app))" in ui
assert "onCancel: { worker.cancel() }" in ui
assert "replacementDiscovery.selectable(record, snapshot: snapshot, current: replacementContext(id))" in ui
assert "OriginalReplacementDiscovery.checkSelection(snapshot, hash: RuntimeOriginalIPA.hash)" in ui
print("UI cancellation and guarded selection wiring passed")
