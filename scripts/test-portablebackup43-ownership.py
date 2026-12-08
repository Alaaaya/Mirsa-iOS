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
        var writes: [String] = []
        let writer = PersonalProjectDraftWriter(delay: 10_000_000) { data, _ in
            writes.append(try JSONDecoder().decode(PersonalProjectDraft.self, from: data).name)
        }
        let target = URL(fileURLWithPath: "/not-written")
        for n in 0..<100 { writer.schedule(PersonalProjectDraft(name: String(n)), to: target) }
        precondition(writes.isEmpty)
        try await gate.beginExclusiveAccess()
        precondition(writes == ["99"])
        writer.schedule(PersonalProjectDraft(name: "rejected"), to: target)
        try writer.flushStrict()
        try await Task.sleep(nanoseconds: 40_000_000)
        precondition(writes == ["99"])
        gate.endExclusiveAccess()
        writer.schedule(PersonalProjectDraft(name: "after"), to: target)
        try await Task.sleep(nanoseconds: 40_000_000)
        // Preserve the original deadline assertion until a native failure has
        // captured evidence. Observe late completion without accepting it as a pass.
        let completedAtDeadline = writes == ["99", "after"]
        if !completedAtDeadline {
            func diagnostic(_ message: String) {
                FileHandle.standardError.write(Data((message + "\n").utf8))
            }
            diagnostic("draft deadline writes=\(writes)")
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            while writes == ["99"], ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            diagnostic("draft bounded completion writes=\(writes)")
        }
        precondition(completedAtDeadline, "draft deadline failed; see actual writes above")
        precondition(writes == ["99", "after"])
        var fail = true
        let failed = PersonalProjectDraftWriter(delay: 1_000_000_000) { data, _ in
            if fail { throw CocoaError(.fileWriteNoPermission) }
            writes.append(try JSONDecoder().decode(PersonalProjectDraft.self, from: data).name)
        }
        failed.schedule(PersonalProjectDraft(name: "retry"), to: target)
        do { try await gate.beginExclusiveAccess(); fatalError("flush failure ignored") } catch {}
        let token = try gate.beginMutation(); gate.endMutation(token)
        fail = false
        try await gate.beginExclusiveAccess()
        precondition(writes == ["99", "after", "retry"])
        gate.endExclusiveAccess()
        print("production draft flush runtime PASS")
    }
}
"""
    (temp/"Draft.swift").write_text(shim+writer+harness)
    subprocess.run([swiftc, "-swift-version", "5", "-parse-as-library", str(ownership), str(root / "ios-app/Apps/LocalFileServer43Core.swift"),
                    str(temp/"Draft.swift"), "-o", str(temp/"draft")], check=True)
    subprocess.run([str(temp/"draft")], check=True)
    files = ["IPATweakLibrary", "PersonalAppsHub", "PersonalProjectPerformance",
             "KeyboardBarSettingsView", "OpenInProjectAttachment", "PersonalSigningOperation",
             "PersonalProjectDetailView", "MirsaStorageView", "SigningQueue", "AutoUpdateNative", "CertificateOTA"]
    subprocess.run([swiftc, "-frontend", "-parse"] +
                   [str(root/f"ios-app/Apps/{name}.swift") for name in files], check=True)
    print("production native hook parse PASS (not Apple SDK typechecking)")
