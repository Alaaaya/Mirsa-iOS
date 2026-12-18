#!/usr/bin/env python3
"""Compile production project policy/model and exercise the worker fence offline.
This proves the core only. Integration coverage is separately required for every
native, background, storage and HTTP mutation route before lock UI is exposed.
"""
from pathlib import Path
import os, shlex, subprocess, tempfile

root = Path(__file__).resolve().parents[1]
harness = r'''
import Foundation
import Dispatch

enum TestFailure: Error { case disk }
func rejects(_ expected: PersonalProjectMutationFence.AccessError, _ operation: () throws -> Void) {
    do { try operation(); preconditionFailure("operation must reject") }
    catch let error as PersonalProjectMutationFence.AccessError { precondition(error == expected) }
    catch { preconditionFailure("unexpected error: \(error)") }
}
@main struct Check {
    static func main() throws {
        let fence = PersonalProjectMutationFence()
        let one = UUID(), two = UUID(), missing = UUID()
        let open = PersonalProjectPolicy()
        let locked = PersonalProjectPolicy(isLocked: true)
        let archived = PersonalProjectPolicy(isArchived: true)
        rejects(.unavailable) { _ = try fence.ticket(for: missing) }
        try fence.replaceSnapshot([one: open, two: open])
        let importing = UUID(), failedImport = UUID()
        let scheduledBeforeImport = try fence.ticket(for: one)
        try fence.register(importing, policy: open) {
            rejects(.busy) { _ = try fence.ticket(for: importing) }
            rejects(.busy) { try fence.replaceSnapshot([:]) }
            rejects(.busy) { try fence.register(importing, policy: open) {} }
        }
        let unaffected = try fence.begin(scheduledBeforeImport); fence.end(unaffected)
        let imported = try fence.begin(fence.ticket(for: importing)); fence.end(imported)
        do {
            try fence.register(failedImport, policy: locked) { throw TestFailure.disk }
            preconditionFailure("registration must propagate disk failure")
        } catch TestFailure.disk {}
        rejects(.unavailable) { _ = try fence.ticket(for: failedImport) }
        try fence.register(failedImport, policy: archived) {}
        rejects(.archived) { _ = try fence.ticket(for: failedImport) }
        let old = try fence.ticket(for: one)
        let lease = try fence.begin(old)
        rejects(.busy) { try fence.setPolicy(locked, for: one) { _ in preconditionFailure() } }
        rejects(.busy) { try fence.replaceSnapshot([:]) }
        rejects(.busy) { _ = try fence.begin(old, exclusive: true) }
        // Unrelated projects remain writable while this project is busy.
        let other = try fence.begin(fence.ticket(for: two))
        fence.end(other)
        fence.end(lease); fence.end(lease) // double release is harmless
        var persisted = false
        try fence.setPolicy(locked, for: one) { policy in
            precondition(policy == locked)
            rejects(.busy) { _ = try fence.ticket(for: one) }
            rejects(.busy) { _ = try fence.policy(for: one) }
            rejects(.busy) { try fence.replaceSnapshot([:]) }
            rejects(.busy) { try fence.setPolicy(open, for: one) { _ in } }
            persisted = true
        }
        precondition(persisted)
        let actualLocked = try fence.policy(for: one)
        precondition(actualLocked == locked)
        rejects(.locked) { _ = try fence.ticket(for: one) }
        rejects(.stale) { _ = try fence.begin(old) }
        try fence.setPolicy(open, for: one) { _ in }
        rejects(.stale) { _ = try fence.begin(old) }
        let afterUnlock = try fence.ticket(for: one)
        try fence.setPolicy(archived, for: one) { _ in }
        rejects(.archived) { _ = try fence.ticket(for: one) }
        try fence.setPolicy(open, for: one) { _ in }
        rejects(.stale) { _ = try fence.begin(afterUnlock) }

        // A failed durable write publishes no policy or generation change.
        let beforeFailure = try fence.ticket(for: one)
        do {
            try fence.setPolicy(locked, for: one) { _ in throw TestFailure.disk }
            preconditionFailure("disk failure must propagate")
        } catch TestFailure.disk {}
        let recovered = try fence.begin(beforeFailure); fence.end(recovered)
        let actualOpen = try fence.policy(for: one)
        precondition(actualOpen == open)

        // A long-running worker keeps its lease despite task cancellation.
        let started = DispatchSemaphore(value: 0), finish = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            do {
                let worker = try fence.begin(fence.ticket(for: one))
                started.signal()
                finish.wait()
                fence.end(worker)
                done.signal()
            } catch { preconditionFailure("worker setup failed: \(error)") }
        }
        precondition(started.wait(timeout: .now() + 5) == .success)
        rejects(.busy) { try fence.setPolicy(locked, for: one) { _ in } }
        finish.signal()
        precondition(done.wait(timeout: .now() + 5) == .success)

        // The transition fence also covers disk writes performed on a worker.
        let persisting = DispatchSemaphore(value: 0), publish = DispatchSemaphore(value: 0)
        let committed = DispatchSemaphore(value: 0)
        let queued = try fence.ticket(for: one)
        DispatchQueue.global().async {
            do {
                try fence.setPolicy(locked, for: one) { _ in
                    persisting.signal(); publish.wait()
                }
                committed.signal()
            } catch { preconditionFailure("transition setup failed: \(error)") }
        }
        precondition(persisting.wait(timeout: .now() + 5) == .success)
        rejects(.busy) { _ = try fence.begin(queued) }
        publish.signal()
        precondition(committed.wait(timeout: .now() + 5) == .success)
        rejects(.stale) { _ = try fence.begin(queued) }
        try fence.setPolicy(open, for: one) { _ in }

        let foreign = PersonalProjectMutationFence()
        try foreign.replaceSnapshot([one: open])
        rejects(.unavailable) { _ = try foreign.begin(fence.ticket(for: one)) }
        let deletion = try fence.begin(fence.ticket(for: one), exclusive: true)
        foreign.end(deletion) // must not release another fence's lease
        rejects(.busy) { _ = try fence.ticket(for: one) }
        rejects(.busy) { try fence.setPolicy(locked, for: one) { _ in } }
        rejects(.stale) { try foreign.didDelete(deletion) }
        try fence.didDelete(deletion)
        fence.end(deletion)
        rejects(.unavailable) { _ = try fence.ticket(for: one) }
        rejects(.stale) { try fence.didDelete(deletion) }
        try fence.replaceSnapshot([one: open, two: locked])
        rejects(.stale) { _ = try fence.begin(beforeFailure) }
        let regular = try fence.begin(fence.ticket(for: one))
        rejects(.stale) { try fence.didDelete(regular) }
        fence.end(regular)

        let beforeInvalidation = try fence.ticket(for: one)
        let inFlight = try fence.begin(beforeInvalidation)
        fence.invalidateSnapshot()
        rejects(.unavailable) { _ = try fence.begin(beforeInvalidation) }
        rejects(.unavailable) { _ = try fence.ticket(for: one) }
        rejects(.unavailable) { try fence.register(UUID(), policy: open) {} }
        rejects(.unavailable) { try fence.setPolicy(open, for: one) { _ in } }
        rejects(.busy) { try fence.replaceSnapshot([:]) }
        fence.end(inFlight)
        try fence.replaceSnapshot([one: open])
        rejects(.stale) { _ = try fence.begin(beforeInvalidation) }
        let repaired = try fence.begin(fence.ticket(for: one)); fence.end(repaired)

        // Decode real pre-.62 metadata, then persist lock/archive independently.
        let original = PersonalLibraryApp(id: one, name: "Project", bundleID: "org.test.app",
                                         version: "1", signed: false, date: Date(timeIntervalSince1970: 123))
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var object = try JSONSerialization.jsonObject(with: encoder.encode(original)) as! [String: Any]
        object.removeValue(forKey: "projectLocked"); object.removeValue(forKey: "projectArchived")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        var decoded = try decoder.decode(PersonalLibraryApp.self, from: legacyData)
        precondition(decoded.projectPolicy == open && decoded.id == one)
        decoded.projectPolicy = PersonalProjectPolicy(isLocked: true, isArchived: true)
        let restored = try decoder.decode(PersonalLibraryApp.self, from: encoder.encode(decoded))
        precondition(restored.projectPolicy == decoded.projectPolicy)
        precondition(restored.name == original.name && restored.date == original.date)
        precondition(restored.filename == original.filename && restored.bundleID == original.bundleID)
        decoded.projectPolicy.isArchived = false
        precondition(decoded.projectPolicy.isLocked && !decoded.projectPolicy.isArchived)
        object["projectLocked"] = "true"
        do {
            _ = try decoder.decode(PersonalLibraryApp.self, from: JSONSerialization.data(withJSONObject: object))
            preconditionFailure("malformed policy must not silently unlock")
        } catch is DecodingError {}
        print("PASS project mutation fence core: worker/transition exclusion, queued-generation invalidation, persistence rollback, exclusive deletion, foreign/double lease rejection, missing-project fail-closed")
        print("PASS project metadata: legacy decode, independent lock/archive roundtrip, identity preservation, malformed-policy rejection")
    }
}
'''
runner = shlex.split(os.environ.get('SWIFT_RUNNER', ''))
with tempfile.TemporaryDirectory() as temp:
    source, binary = Path(temp)/'check.swift', Path(temp)/'check'
    source.write_text(harness)
    production = [root/'ios-app/Apps'/name for name in
                  ('PersonalProjectMutationFence.swift', 'PersonalLibraryApp.swift')]
    subprocess.run(runner + ['swiftc', '-parse-as-library', '-swift-version', '5'] +
                   list(map(str, production)) + [str(source), '-o', str(binary)],
                   check=True, timeout=90)
    subprocess.run(runner + [str(binary)], check=True, timeout=30)
