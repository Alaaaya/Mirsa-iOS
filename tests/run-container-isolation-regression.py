#!/usr/bin/env python3
"""Compile exact production conflict resolver with unavailable UI/editor boundaries stubbed.
Exercises production ID selection, dependency forwarding and failure/cancel paths.
Does NOT execute the native editor, signing, or installer."""
import os, subprocess, tempfile
from pathlib import Path
root = Path(__file__).resolve().parents[1]
source = (root / "ios-app/Apps/AppsStore.swift").read_text()
method = source[source.index("    @discardableResult\n    func resolveContainerInstallConflict"):source.index("    /// Finish the import into the chosen location.")]
stub = r"""
import Foundation
enum ContainerInstallConflictChoice { case replaceKeepingData, newIsolated, cancel }
enum SideloadError: Error { case message(String) }
struct AppViewModel {}
struct IPAEditOptions {
    var displayName: String; var version: String; var bundleID: String
    var tweakIDs: Set<UUID> = []
}
struct Pending {
    var id = UUID(); var name = "IG"; var version = "1"; var bundleID = "com.burbn.instagram"
    var editOptions: IPAEditOptions?
    var replacingContainerID: String?; var replacementDataIdentity: Int?
}
struct Conflict { let id: UUID; var existingID = "com.burbn.instagram"; var canReplaceKeepingData = true; var dataIdentity: Int? = 42 }
struct App { let id: String }
enum Location { case container }
@MainActor final class IPATweakLibrary {
    static let shared = IPATweakLibrary()
    var fixture: [UUID: URL] = [:]; var requested: Set<UUID> = []; var fail = false
    func urls(for ids: Set<UUID>) throws -> [URL] {
        requested = ids
        if fail { throw SideloadError.message("missing dependency") }
        return try ids.sorted { $0.uuidString < $1.uuidString }.map {
            guard let url = fixture[$0] else { throw SideloadError.message("missing dependency") }
            return url
        }
    }
}
@MainActor final class Harness {
    static var root = FileManager.default.temporaryDirectory
    var pendingInstallInProgress = false; var busy: String?
    var error: String?; var pendingInstallMessage: String?; var lastPendingInstallSucceeded: Bool?
    var containerInstallConflict: Conflict?; var pending: Pending?; var apps: [App] = []
    var forwarded: [URL] = []; var edited: IPAEditOptions?; var committed = false; var editFails = false
    static func appDir(_ id: String) -> URL { root.appendingPathComponent("Applications/\(id).app") }
    static func dataDir(_ id: String) -> URL { root.appendingPathComponent("Data/\(id)") }
    static func originalIPA(_ id: String) -> URL { root.appendingPathComponent("Originals/\(id).ipa") }
    static func containerDataIdentity(_ id: String) throws -> Int { 42 }
    func editPending(_ options: IPAEditOptions, libraries: [URL]) async throws {
        if editFails { throw SideloadError.message("editor failed") }
        edited = options; forwarded = libraries; pending?.bundleID = options.bundleID
    }
    func commitPending(to: Location, vm: AppViewModel?) async -> Bool { committed = true; return true }
"""
# Raw Swift interpolation is intentionally preserved.
stub = stub.replace('\\\\(', '\\(')
test = r"""
}
@main struct Main {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        Harness.root = root
        let oldID = "com.burbn.instagram"
        let oldData = Harness.dataDir(oldID)
        try fm.createDirectory(at: oldData, withIntermediateDirectories: true)
        let marker = oldData.appendingPathComponent("sentinel")
        let bytes = Data("original data must survive".utf8)
        try bytes.write(to: marker)
        let inode = try fm.attributesOfItem(atPath: marker.path)[.systemFileNumber] as! NSNumber
        let dep1 = UUID(), dep2 = UUID()
        IPATweakLibrary.shared.fixture = [dep1: root.appendingPathComponent("first.dylib"), dep2: root.appendingPathComponent("second.dylib")]
        func fixture(deps: Set<UUID> = [dep1, dep2], withOptions: Bool = true) -> Harness {
            let h = Harness()
            var p = Pending()
            if withOptions {
                p.editOptions = IPAEditOptions(displayName: "Custom", version: "55", bundleID: oldID, tweakIDs: deps)
            }
            h.pending = p
            h.containerInstallConflict = Conflict(id: p.id)
            h.apps = [App(id: oldID)]
            return h
        }
        var seen = Set<String>()
        for _ in 0..<100 {
            let h = fixture()
            let ok = await h.resolveContainerInstallConflict(.newIsolated, vm: nil)
            precondition(ok && h.committed)
            let edited = h.edited!
            precondition(edited.bundleID.hasPrefix(oldID + ".copy") && edited.bundleID != oldID)
            precondition(seen.insert(edited.bundleID).inserted)
            let suffix = String(edited.bundleID.suffix(32))
            precondition(suffix.count == 32 && suffix.allSatisfy { $0.isHexDigit })
            precondition(Harness.dataDir(edited.bundleID) != oldData)
            precondition(!fm.fileExists(atPath: Harness.dataDir(edited.bundleID).path))
            precondition(edited.tweakIDs == [dep1, dep2] && edited.displayName == "Custom" && edited.version == "55")
            precondition(Set(h.forwarded) == Set(IPATweakLibrary.shared.fixture.values))
            precondition(IPATweakLibrary.shared.requested == [dep1, dep2])
            precondition(try Data(contentsOf: marker) == bytes)
            precondition(try fm.attributesOfItem(atPath: marker.path)[.systemFileNumber] as! NSNumber == inode)
        }
        let noOptions = fixture(withOptions: false)
        precondition(await noOptions.resolveContainerInstallConflict(.newIsolated, vm: nil))
        precondition(noOptions.forwarded.isEmpty && noOptions.edited?.version == "1")
        let missing = fixture()
        IPATweakLibrary.shared.fail = true
        precondition(!(await missing.resolveContainerInstallConflict(.newIsolated, vm: nil)))
        precondition(missing.edited == nil && !missing.committed)
        IPATweakLibrary.shared.fail = false
        let brokenEditor = fixture(); brokenEditor.editFails = true
        precondition(!(await brokenEditor.resolveContainerInstallConflict(.newIsolated, vm: nil)))
        precondition(!brokenEditor.committed)
        let cancel = fixture()
        precondition(!(await cancel.resolveContainerInstallConflict(.cancel, vm: nil)))
        precondition(cancel.edited == nil && !cancel.committed)
        let stale = fixture(); stale.pending?.id = UUID()
        precondition(!(await stale.resolveContainerInstallConflict(.newIsolated, vm: nil)))
        precondition(stale.edited == nil && !stale.committed)
        print("PASS exact production resolver compiled: 100 unique isolated IDs/data paths; original bytes/inode unchanged; actual selected dependency URLs forwarded; missing dependencies/editor failure/cancel/stale selection fail closed")
        print("LIMIT editor/installer boundaries stubbed; native end-to-end installation remains unverified")
    }
}
"""
# Swift precondition's autoclosure cannot await/throw.
import re
counter = 0
def unwrap(m):
    global counter
    counter += 1
    return f"let assertion{counter} = {m.group(1)}\n        precondition(assertion{counter})"
test = re.sub(r'precondition\(([^\n]*(?:await|try )[^\n]*)\)', unwrap, test)
with tempfile.TemporaryDirectory(prefix="mirsa-isolation-") as temp:
    path = Path(temp) / "Regression.swift"
    path.write_text(stub + method + test)
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-parse-as-library", "-swift-version", "5", str(path), "-o", str(Path(temp) / "regression")], check=True)
    subprocess.run([str(Path(temp) / "regression")], check=True)
