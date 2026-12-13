#!/usr/bin/env python3
"""Compile and execute production payload resolver with real pinned IPA on macOS.
Only the existing Rust FFI extractor boundary is replaced with system ditto.
Actual Rust extractor is separately built/tested by the normal device pipeline.
No signing, account, device, install, or uninstall calls occur.
"""
import os, subprocess, tempfile
from pathlib import Path

root=Path(__file__).resolve().parents[1]
payload=root/"build/MirsaEmbedded46.ipa"
assert payload.exists(), "Fetch verified embedded46 before runtime tests"
source=(root/"ios-app/Apps/SetupEmbedded46.swift").read_text()
source += "\n" + (root/"ios-app/Apps/SelfInstallIdentity44.swift").read_text()
source += r'''
enum SideloadError: Error { case message(String) }
enum IPAEditorService {
    static var mode = ""
    static var calls = 0
    static func app(in root: URL) throws -> URL {
        let apps = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Payload"),
            includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
        guard apps.count == 1 else { throw SideloadError.message("bad app inventory") }
        return apps[0]
    }
    static func run(_ op: String, input: URL, output: URL) throws {
        precondition(op == "extract")
        calls += 1
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", input.path, output.path]
        try p.run(); p.waitUntilExit()
        precondition(p.terminationStatus == 0)
        let application = try app(in: output)
        if mode == "oldMain" || mode == "oldExtension" {
            let node = mode == "oldMain" ? application : application.appendingPathComponent("PlugIns/MirsaActivity.appex")
            // Locate extension without assuming its published name.
            let infoURL: URL
            if mode == "oldExtension" {
                let plugins = try FileManager.default.contentsOfDirectory(at: application.appendingPathComponent("PlugIns"), includingPropertiesForKeys: nil)
                infoURL = plugins.first(where: { $0.pathExtension == "appex" })!.appendingPathComponent("Info.plist")
            } else { infoURL = node.appendingPathComponent("Info.plist") }
            let info = NSMutableDictionary(contentsOf: infoURL)!
            info["CFBundleVersion"] = "8.544.44"
            precondition(info.write(to: infoURL, atomically: true))
        } else if mode == "recursive" {
            try Data("bad".utf8).write(to: application.appendingPathComponent(SetupEmbedded46.resource))
        }
    }
}
let fm = FileManager.default
let original = URL(fileURLWithPath: CommandLine.arguments[1])
let test = fm.temporaryDirectory.appendingPathComponent("setup615-test-\(UUID().uuidString)")
try fm.createDirectory(at: test, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: test) }
let resource = test.appendingPathComponent(SetupEmbedded46.resource)
func reject(_ body: () throws -> Void) {
    do { try body(); fatalError("accepted invalid payload") } catch {}
}
reject { _ = try SetupEmbedded46.prepare(bundle: test) }
precondition(IPAEditorService.calls == 0)
try Data("corrupted".utf8).write(to: resource)
reject { _ = try SetupEmbedded46.prepare(bundle: test) }
precondition(IPAEditorService.calls == 0)
try fm.removeItem(at: resource)
try fm.copyItem(at: original, to: resource)
let before = try Data(contentsOf: resource)
let staged = try SetupEmbedded46.prepare(bundle: test)
let main = NSDictionary(contentsOf: staged.app.appendingPathComponent("Info.plist"))!
precondition(main["CFBundleVersion"] as? String == "8.544.46")
precondition(main["CFBundleShortVersionString"] as? String == "2.9.8")
precondition(main["CFBundleIdentifier"] as? String == "com.alaa.mirsa")
precondition(!fm.fileExists(atPath: staged.app.appendingPathComponent(SetupEmbedded46.resource).path))
let work = staged.directory
staged.cleanup()
precondition(!fm.fileExists(atPath: work.path))
for mode in ["oldMain", "oldExtension", "recursive"] {
    IPAEditorService.mode = mode
    reject { _ = try SetupEmbedded46.prepare(bundle: test) }
}
let after = try Data(contentsOf: resource)
precondition(before == after)
print("PASS production Swift pinned resolver: real 46 accepted; missing/hash tampering rejected before extraction; wrong main/extension/recursive rejected; staged cleanup; original IPA untouched")
'''
with tempfile.TemporaryDirectory(prefix="embedded46-runtime-") as tmp:
    p=Path(tmp)
    (p/"main.swift").write_text(source)
    subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5",str(p/"main.swift"),"-o",str(p/"test")],check=True)
    subprocess.run([str(p/"test"),str(payload)],check=True)
