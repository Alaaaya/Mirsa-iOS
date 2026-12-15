#!/usr/bin/env python3
"""Compile exact production snapshot export and descriptor reader (no Foundation/Crypto stubs)."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
source = (root / "ios-app/Apps/GuestProvenanceDiagnostic.swift").read_text()
export = source[source.index("    /// Pin and read the report"):source.index("    final class Reader")]
reader = source[source.index("    final class Reader"):source.index("        func data(_ path:")]
swift = """import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
enum GuestProvenanceDiagnostic {
enum Failure: Error { case message(String) }
""" + export + reader + "\n}\n}\n"
swift += r"""
@main struct Main {
    static func main() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let home = base.appendingPathComponent("home")
        let diagnostics = home.appendingPathComponent("Documents/Diagnostics")
        let temporary = home.appendingPathComponent("tmp")
        try fm.createDirectory(at: diagnostics, withIntermediateDirectories: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        let name = "notes-probe-" + UUID().uuidString + ".txt"
        let report = diagnostics.appendingPathComponent(name)
        let content = Data("notes_probe_version=1 mode=discovery_only\nactual_read_URL=UNAVAILABLE\n".utf8)
        func put(_ bytes: Data = content) throws {
            try bytes.write(to: report)
            precondition(chmod(report.path, 0o600) == 0)
        }
        func fails(_ label: String, name: String? = nil) {
            do { _ = try GuestProvenanceDiagnostic.exportNotesProbe(name: name ?? report.lastPathComponent, trustedHome: home); fatalError("accepted " + label) }
            catch { print("PASS reject " + label) }
        }
        try put()
        let snapshot = try GuestProvenanceDiagnostic.exportNotesProbe(name: name, trustedHome: home)
        precondition(snapshot != report && snapshot.path.hasPrefix(temporary.path + "/"))
        let exported = try Data(contentsOf: snapshot)
        precondition(exported == content)
        let attrs = try fm.attributesOfItem(atPath: snapshot.path)
        precondition(attrs[.posixPermissions] as! NSNumber == 0o600)
        let folderAttrs = try fm.attributesOfItem(atPath: snapshot.deletingLastPathComponent().path)
        precondition(folderAttrs[.posixPermissions] as! NSNumber == 0o700)
        try fm.removeItem(at: report)
        let secret = base.appendingPathComponent("secret")
        try Data("UNRELATED SECRET".utf8).write(to: secret)
        try fm.createSymbolicLink(at: report, withDestinationURL: secret)
        fails("leaf symlink")
        precondition(try Data(contentsOf: snapshot) == content)
        try fm.removeItem(at: report)
        try fm.linkItem(at: secret, to: report)
        precondition(chmod(secret.path, 0o600) == 0)
        fails("hardlink")
        try fm.removeItem(at: report)
        try put(Data("UNRELATED SECRET".utf8)); fails("non-report content")
        try put(); precondition(chmod(report.path, 0o644) == 0); fails("nonprivate mode")
        try put(Data(repeating: 65, count: 32769)); fails("oversize")
        try fm.removeItem(at: report)
        precondition(mkfifo(report.path, 0o600) == 0); fails("FIFO without blocking")
        try fm.removeItem(at: report)
        try fm.createDirectory(at: report, withIntermediateDirectories: false); fails("directory")
        try fm.removeItem(at: report); try put()
        fails("traversal", name: "../" + name)
        fails("invalid UUID", name: "notes-probe-bad.txt")
        for ancestor in [diagnostics, home.appendingPathComponent("Documents"), temporary] {
            let saved = ancestor.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at: ancestor, to: saved)
            try fm.createSymbolicLink(at: ancestor, withDestinationURL: saved)
            fails("ancestor symlink " + ancestor.lastPathComponent)
            try fm.removeItem(at: ancestor)
            try fm.moveItem(at: saved, to: ancestor)
        }
        // Exact production reader pins descriptors. Replacing the pathname after
        // open does not redirect reads to the attacker-selected replacement.
        let reader = GuestProvenanceDiagnostic.Reader(root: home, trustedHome: home)
        let pinned = try reader.openRelative("Documents/Diagnostics/" + name)
        defer { close(pinned) }
        try fm.removeItem(at: report)
        try fm.createSymbolicLink(at: report, withDestinationURL: secret)
        var buffer = [UInt8](repeating: 0, count: 32768)
        let count = read(pinned, &buffer, buffer.count)
        precondition(count == content.count && Data(buffer.prefix(count)) == content)
        print("PASS pinned descriptor survives source replacement; snapshot survives later source symlink replacement")
        print("PASS compiled production nofollow snapshot export; native share-sheet integration remains unverified")
    }
}
"""
# Throwing expressions cannot be evaluated inside precondition's autoclosure.
swift = swift.replace("        precondition(try Data(contentsOf: snapshot) == content)",
    "        let preservedSnapshot = try Data(contentsOf: snapshot)\n        precondition(preservedSnapshot == content)")
view = (root / "ios-app/Apps/AppsView.swift").read_text()
action = view[view.index('Button {\n                    do {\n                        guard let name = UserDefaults.standard.string(forKey: "mirsa.notesProbe.lastHostReport")'):view.index('label: { Label(tr("Share Notes probe report"')]
assert "diagnosticShareURL = try GuestProvenanceDiagnostic.exportNotesProbe(name: name)" in action
assert ".appendingPathComponent" not in action
assert "read(source," in export and "O_EXCL | O_NOFOLLOW" in export
assert "Data(contentsOf:" not in export and "lstat(" not in export
with tempfile.TemporaryDirectory(prefix="mirsa-share-") as temp:
    path = Path(temp) / "Share.swift"
    path.write_text(swift)
    exe = str(Path(temp) / "share")
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5", "-parse-as-library", str(path), "-o", exe], check=True)
    subprocess.run([exe], check=True, timeout=20)
print("PASS share caller source contract: only new secure snapshot URL reaches existing share sheet")
