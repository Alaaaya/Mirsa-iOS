#!/usr/bin/env python3
"""Run actual batch coordinator with real project/root fences and gated workers.
The injection tests lifetime/ordering, not native hashing or SwiftUI rendering.
"""
from pathlib import Path
import os, shlex, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
source = (root / "ios-app/Apps/OpenInProjectAttachment.swift").read_text()
batch = source[source.index("@MainActor\nfinal class ProjectAttachmentBatch"):source.index("\nstruct ProjectAttachmentBatchProgress")]
shim = r'''
import Foundation
protocol ObservableObject {}
@propertyWrapper struct Published<T> {
    var wrappedValue: T
    init(wrappedValue: T) { self.wrappedValue = wrappedValue }
}
struct IPATweak: Sendable { var targetBundleIDs: [String]? = nil }

@MainActor enum PersonalProjectDraftWriter { static func flushAll() throws {} }
@MainActor enum ProjectAttachmentStore {
    static func attach(_ additions: [IPATweak], to app: PersonalLibraryApp,
                       ticket: PersonalProjectMutationFence.Ticket,
                       priority: TaskPriority, requiredBundleID: String?) async throws {}
}
@MainActor final class Gate {
    var held = false
    var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        held = true
        await withCheckedContinuation { continuation = $0 }
        held = false
    }
    func release() { continuation?.resume(); continuation = nil }
}
@MainActor func until(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 {
        if condition() { return }
        try await Task.sleep(nanoseconds: 1_000_000)
    }
    preconditionFailure("bounded fixture wait expired")
}
@main struct Check {
    @MainActor static func main() async throws {
        let ownership = PortableBackup43Ownership.shared
        try ownership.configureStartupRecovery {}
        let fence = PersonalProjectMutationFence.shared
        func app(_ date: Double, signed: Double? = nil) -> PersonalLibraryApp {
            var app = PersonalLibraryApp(id: UUID(), name: "fixture", bundleID: "org.test", version: "1",
                                         signed: false, date: Date(timeIntervalSince1970: date))
            app.lastSignedAt = signed.map { Date(timeIntervalSince1970: $0) }
            return app
        }
        let newest = app(1, signed: 30), middle = app(20), oldest = app(10)
        let apps = [oldest, newest, middle]
        try fence.replaceSnapshot(Dictionary(uniqueKeysWithValues: apps.map { ($0.id, .init()) }))
        let targets = try apps.map { ProjectAttachmentBatch.Target(app: $0, ticket: try fence.ticket(for: $0.id)) }
        let gate = Gate()
        var visits: [(UUID, Bool)] = []
        var activeWorkers = 0
        let batch = ProjectAttachmentBatch { _, app, ticket, background, _ in
            guard try fence.ticket(for: app.id) == ticket else { throw PersonalProjectMutationFence.AccessError.stale }
            let lease = try fence.begin(ticket)
            defer { fence.end(lease) }
            let rootLease = try ownership.beginMutation()
            defer { ownership.endMutation(rootLease) }
            activeWorkers += 1
            defer { activeWorkers -= 1 }
            precondition(activeWorkers == 1, "tail must be serial")
            visits.append((app.id, background))
            if app.id == middle.id { await gate.wait() }
            try Task.checkCancellation()
        }
        let first = try await batch.start([IPATweak()], targets: targets)
        precondition(first && visits.first?.0 == newest.id && visits.first?.1 == false)
        try await until { gate.held }
        precondition(batch.running && visits.count == 2 && visits[1].1)
        // The sheet has already received the foreground result, while the
        // coordinator still owns this background worker and both real leases.
        do { _ = try fence.begin(fence.ticket(for: middle.id), exclusive: true); preconditionFailure("worker lease lost") }
        catch PersonalProjectMutationFence.AccessError.busy {}
        do { try fence.setPolicy(.init(isLocked: true), for: middle.id) { _ in }; preconditionFailure("active worker locked") }
        catch PersonalProjectMutationFence.AccessError.busy {}
        do { try await ownership.beginExclusiveAccess(); preconditionFailure("root lease lost") } catch {}
        // Changing a queued project twice must not refresh its captured ticket.
        try fence.setPolicy(.init(isLocked: true), for: oldest.id) { _ in }
        try fence.setPolicy(.init(), for: oldest.id) { _ in }
        do { _ = try await batch.start([], targets: targets); preconditionFailure("overlapping batch") } catch {}
        gate.release()
        try await until { !batch.running }
        try await until { batch.entries.map(\.status) == [.succeeded, .succeeded, .failed] }
        // Await the coalesced observable snapshot, not a scheduler-dependent sleep.
        precondition(visits.map(\.0) == [newest.id, middle.id])
        precondition(batch.entries.map(\.status) == [.succeeded, .succeeded, .failed])
        precondition(batch.entries.last?.error != nil && activeWorkers == 0)
        batch.clearFinished()
        try await until { batch.entries.isEmpty }
        precondition(batch.entries.isEmpty)

        // Cancelling a utility job never releases its leases before the actual
        // uncancellable worker returns, and the unstarted tail is not run.
        try fence.replaceSnapshot(Dictionary(uniqueKeysWithValues: apps.map { ($0.id, .init()) }))
        let fresh = try apps.map { ProjectAttachmentBatch.Target(app: $0, ticket: try fence.ticket(for: $0.id)) }
        visits = []
        _ = try await batch.start([], targets: fresh)
        try await until { gate.held }
        batch.cancelRemaining()
        precondition(batch.running && activeWorkers == 1)
        do { _ = try fence.begin(fence.ticket(for: middle.id), exclusive: true); preconditionFailure("cancel released active lease") }
        catch PersonalProjectMutationFence.AccessError.busy {}
        gate.release()
        try await until { !batch.running }
        try await until { batch.entries.map(\.status) == [.succeeded, .cancelled, .cancelled] }
        precondition(batch.entries.map(\.status) == [.succeeded, .cancelled, .cancelled])
        precondition(visits.map(\.0) == [newest.id, middle.id] && activeWorkers == 0)
        // All leases actually drained.
        let exclusive = try fence.begin(fence.ticket(for: middle.id), exclusive: true); fence.end(exclusive)

        // Foreground failure does not starve the remaining projects.
        var calls = [UUID]()
        let failureBatch = ProjectAttachmentBatch { _, app, _, background, _ in
            calls.append(app.id)
            if !background { throw CocoaError(.fileWriteNoPermission) }
        }
        let failedFirst = try await failureBatch.start([], targets: fresh)
        precondition(!failedFirst)
        try await until { !failureBatch.running }
        try await until { failureBatch.entries.map(\.status) == [.failed, .succeeded, .succeeded] }
        precondition(calls == [newest.id, middle.id, oldest.id])
        precondition(failureBatch.entries.map(\.status) == [.failed, .succeeded, .succeeded])
        do { _ = try await failureBatch.start([], targets: [fresh[0], fresh[0]]); preconditionFailure("duplicate target") } catch {}
        do { _ = try await failureBatch.start([], targets: []); preconditionFailure("empty target") } catch {}

        // Actual metadata resolver, not name-based matching or selected projects.
        let declared = [IPATweak(targetBundleIDs: ["org.test"])]
        let bundles = Dictionary(uniqueKeysWithValues: fresh.map { ($0.app.id, "org.test") })
        let matching = ProjectAttachmentBatch.matchingTargets(declared, captured: fresh, bundleIDs: bundles)
        precondition(matching.count == 3 && matching.allSatisfy { $0.requiredBundleID == "org.test" })
        precondition(matching.map(\.ticket) == fresh.map(\.ticket))
        precondition(ProjectAttachmentBatch.matchingTargets([IPATweak()], captured: fresh, bundleIDs: bundles).isEmpty)
        precondition(ProjectAttachmentBatch.matchingTargets(declared, captured: fresh, bundleIDs: [:]).isEmpty)
        var edited = bundles; edited[newest.id] = "org.Test"
        let exact = ProjectAttachmentBatch.matchingTargets(declared, captured: fresh, bundleIDs: edited)
        precondition(exact.count == 2 && !exact.contains { $0.app.id == newest.id })
        var blocked = fresh
        var lockedApp = blocked[0].app; lockedApp.projectLocked = true
        blocked[0] = .init(app: lockedApp, ticket: blocked[0].ticket)
        precondition(ProjectAttachmentBatch.matchingTargets(declared, captured: blocked, bundleIDs: bundles).count == 2)
        var matchingVisits: [(UUID, Bool, String?)] = []
        let matchingBatch = ProjectAttachmentBatch { _, app, _, background, requiredBundleID in
            matchingVisits.append((app.id, background, requiredBundleID))
        }
        _ = try await matchingBatch.start(declared, targets: matching)
        try await until { !matchingBatch.running }
        precondition(matchingVisits.map { $0.0 } == [newest.id, middle.id, oldest.id])
        precondition(!matchingVisits[0].1 && matchingVisits.dropFirst().allSatisfy { $0.1 })
        precondition(matchingVisits.allSatisfy { $0.2 == "org.test" })

        print("PASS actual automatic resolver and batch: declared effective bundle exact match, missing metadata/manual-only, protected policy exclusion, original ticket retention, newest foreground and utility tail")

        // Equal timestamps use UUID order regardless of selection order.
        let a = app(1), b = app(1)
        try fence.replaceSnapshot([a.id: .init(), b.id: .init()])
        let ties = try [a, b].map { ProjectAttachmentBatch.Target(app: $0, ticket: try fence.ticket(for: $0.id)) }
        calls = []
        let tieBatch = ProjectAttachmentBatch { _, app, _, _, _ in calls.append(app.id) }
        _ = try await tieBatch.start([], targets: ties.reversed())
        try await until { !tieBatch.running }
        precondition(calls == [a.id, b.id].sorted { $0.uuidString < $1.uuidString })
        print("PASS actual batch: newest foreground, serial independent utility tail, captured stale-ticket denial, retained root/project leases through cancellation, failure isolation, duplicate/overlap rejection, deterministic ties, progress snapshot")
    }
}
'''
with tempfile.TemporaryDirectory(prefix="mirsa62-attachment-batch-") as temp:
    main, binary = Path(temp) / "main.swift", Path(temp) / "check"
    metadataSource = (root / "ios-app/Apps/IPATweakImport.swift").read_text()
    metadata = metadataSource[metadataSource.index("struct IPATweakImportCandidate:"):metadataSource.index("\nstruct IPATweakImportChoice:")]
    metadata += "\n" + metadataSource[metadataSource.index("enum TweakBundleMetadata {"):]
    main.write_text("import Foundation\n" + metadata + "\n" + shim.replace("@main struct Check", batch + "\n@main struct Check"))
    runner = shlex.split(os.environ.get("SWIFT_RUNNER", ""))
    files = ["PersonalLibraryApp.swift", "PersonalProjectMutationFence.swift", "PortableBackup43Ownership.swift", "LocalFileServer43Core.swift"]
    subprocess.run(runner + ["swiftc", "-parse-as-library", "-swift-version", "5"] +
                   [str(root / "ios-app/Apps" / f) for f in files] + [str(main), "-o", str(binary)], check=True, timeout=90)
    subprocess.run(runner + [str(binary)], check=True, timeout=30)
start = source[source.index("    private func start(automatic:"):]
assert start.index("tickets = try Dictionary") < start.index("try await tweaks.addFile")
assert "Target(app: app, ticket: ticket)" in start and "attachmentBatch.start([item], targets: queued)" in start
assert "if !handedOff, completed.isEmpty, importedWasCreated" in source and "handedOff = true" in start
assert "Task.detached(priority: priority)" in source
assert source.count("PersonalProjectDraftWriter.flush(project: app.id)") == 2
assert "Task(priority: .utility)" in batch and "100_000_000" in batch
hub = (root / "ios-app/Apps/PersonalAppsHub.swift").read_text()
assert "ProjectAttachmentBatchProgress(visibleProjectIDs: Set(hiddenStore.visible" in hub
print("PASS source binds native sheet/coordinator/hub progress and targeted writer flush (not Apple rendering or automatic match proof)")
