#!/usr/bin/env python3
"""Foundation-only real ownership/draft runtime checks. SDK builds remain required."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
swiftc = os.environ.get("SWIFTC") or shutil.which("swiftc")
if not swiftc:
    raise SystemExit("Set SWIFTC to an existing Swift compiler")
with tempfile.TemporaryDirectory(prefix="ownership43-") as temporary:
    temp = Path(temporary)
    ownership = root / "ios-app/Apps/PortableBackup43Ownership.swift"
    subprocess.run([swiftc, "-swift-version", "5", "-parse-as-library", str(ownership), str(root / "ios-app/Apps/LocalFileServer43Core.swift"),
                    str(root / "tests/PortableBackup43OwnershipTests.swift"), "-o", str(temp/"ownership")], check=True)
    subprocess.run([str(temp/"ownership")], check=True)
    production = (root/"ios-app/Apps/PersonalProjectPerformance.swift").read_text()
    writer = production[production.index("@MainActor\nfinal class PersonalProjectDraftWriter"):production.index("/// UI metadata only.")]
    # Linux lacks ObjC NSHashTable/Combine. These are harness-only registration
    # and marker shims; the persistence writer and ownership remain byte exact.
    shim = """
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
"""
    harness = r"""
@main struct DraftTests {
    @MainActor static func main() async throws {
        let gate = PortableBackup43Ownership.shared
        try gate.configureStartupRecovery {}
        let fence = PersonalProjectMutationFence.shared
        let project = UUID(), other = UUID()
        try fence.replaceSnapshot([project: PersonalProjectPolicy()])
        var writes: [String] = []
        let writer = PersonalProjectDraftWriter(delay: 10_000_000) { data, _ in
            writes.append(try JSONDecoder().decode(PersonalProjectDraft.self, from: data).name)
        }
        let target = URL(fileURLWithPath: "/not-written")
        for n in 0..<100 { writer.schedule(PersonalProjectDraft(name: String(n)), to: target, project: project) }
        precondition(writes.isEmpty)
        try await gate.beginExclusiveAccess()
        precondition(writes == ["99"])
        writer.schedule(PersonalProjectDraft(name: "rejected"), to: target, project: project)
        try writer.flushStrict()
        try await Task.sleep(nanoseconds: 40_000_000)
        precondition(writes == ["99"])
        gate.endExclusiveAccess()
        writer.schedule(PersonalProjectDraft(name: "after"), to: target, project: project)
        // Native CI observed ["99"] at 40ms, then ["99", "after"]:
        // debounce is a minimum delay, not a 40ms completion SLA. Await the
        // actual write callback's ordered result, bounded by a monotonic deadline.
        // Stop on unexpected writes too, so duplicates/rejections fail immediately.
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while writes == ["99"], ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        if writes != ["99", "after"] {
            FileHandle.standardError.write(Data("draft completion writes=\(writes)\n".utf8))
        }
        precondition(writes == ["99", "after"])
        var fail = true
        let failed = PersonalProjectDraftWriter(delay: 1_000_000_000) { data, _ in
            if fail { throw CocoaError(.fileWriteNoPermission) }
            writes.append(try JSONDecoder().decode(PersonalProjectDraft.self, from: data).name)
        }
        failed.schedule(PersonalProjectDraft(name: "retry"), to: target, project: project)
        do { try await gate.beginExclusiveAccess(); fatalError("flush failure ignored") } catch {}
        let token = try gate.beginMutation(); gate.endMutation(token)
        fail = false
        try await gate.beginExclusiveAccess()
        precondition(writes == ["99", "after", "retry"])
        gate.endExclusiveAccess()
        // Import registration must preserve queued generations for existing apps.
        writer.schedule(PersonalProjectDraft(name: "before-import"), to: target, project: project)
        try fence.register(other, policy: PersonalProjectPolicy()) {}
        try writer.flushStrict()
        precondition(writes.last == "before-import")

        // Capture at schedule. Lock then unlock must never revive an old edit.
        writer.schedule(PersonalProjectDraft(name: "stale"), to: target, project: project)
        try fence.setPolicy(PersonalProjectPolicy(isLocked: true), for: project) { _ in }
        precondition(!writer.schedule(PersonalProjectDraft(name: "locked"), to: target, project: project))
        try fence.setPolicy(PersonalProjectPolicy(), for: project) { _ in }
        try PersonalProjectDraftWriter.flushAll()
        precondition(writes.last == "before-import")
        writer.schedule(PersonalProjectDraft(name: "old-generation"), to: target, project: project)
        try fence.setPolicy(PersonalProjectPolicy(isLocked: true), for: project) { _ in }
        try fence.setPolicy(PersonalProjectPolicy(), for: project) { _ in }
        try await gate.beginExclusiveAccess()
        gate.endExclusiveAccess()
        precondition(writes.last == "before-import")

        writer.schedule(PersonalProjectDraft(name: "archived"), to: target, project: project)
        try fence.setPolicy(PersonalProjectPolicy(isArchived: true), for: project) { _ in }
        try PersonalProjectDraftWriter.flushAll()
        try fence.setPolicy(PersonalProjectPolicy(), for: project) { _ in }
        writer.schedule(PersonalProjectDraft(name: "reloaded"), to: target, project: project)
        try fence.replaceSnapshot([project: PersonalProjectPolicy(), other: PersonalProjectPolicy()])
        try PersonalProjectDraftWriter.flushAll()
        writer.schedule(PersonalProjectDraft(name: "deleted"), to: target, project: project)
        let deletion = try fence.begin(fence.ticket(for: project), exclusive: true)
        try fence.didDelete(deletion); fence.end(deletion)
        try await gate.beginExclusiveAccess()
        gate.endExclusiveAccess()
        precondition(writes.last == "before-import")
        precondition(!writer.schedule(PersonalProjectDraft(name: "missing"), to: target, project: project))
        // A different project stays usable, even after stale writers are flushed.
        writer.schedule(PersonalProjectDraft(name: "other"), to: target, project: other)
        try writer.flushStrict()
        precondition(writes.last == "other")
        writer.schedule(PersonalProjectDraft(name: "unreadable-index"), to: target, project: other)
        fence.invalidateSnapshot()
        try PersonalProjectDraftWriter.flushAll()
        precondition(writes.last == "other")
        try fence.replaceSnapshot([other: PersonalProjectPolicy()])
        print("production draft flush runtime PASS, schedule tickets and import/lock/archive/reload/delete/corrupt-index invalidation PASS")
    }
}
"""
    (temp/"Draft.swift").write_text(shim+writer+harness)
    subprocess.run([swiftc, "-swift-version", "5", "-parse-as-library", str(ownership), str(root / "ios-app/Apps/LocalFileServer43Core.swift"),
                    str(root/"ios-app/Apps/PersonalProjectMutationFence.swift"),
                    str(root/"ios-app/Apps/PersonalLibraryApp.swift"),
                    str(temp/"Draft.swift"), "-o", str(temp/"draft")], check=True)
    subprocess.run([str(temp/"draft")], check=True)
    files = ["IPATweakLibrary", "PersonalAppsHub", "PersonalProjectPerformance",
             "KeyboardBarSettingsView", "OpenInProjectAttachment", "PersonalSigningOperation",
             "PersonalProjectDetailView", "MirsaStorageView", "SigningQueue", "AutoUpdateNative", "CertificateOTA"]
    subprocess.run([swiftc, "-frontend", "-parse"] +
                   [str(root/f"ios-app/Apps/{name}.swift") for name in files], check=True)
    print("production native hook parse PASS (not Apple SDK typechecking)")
