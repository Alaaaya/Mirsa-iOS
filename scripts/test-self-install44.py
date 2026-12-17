#!/usr/bin/env python3
"""Execute production self-copy identity preparation, not a duplicate mapper."""
import os, subprocess, tempfile
from pathlib import Path
root = Path(__file__).resolve().parents[1]
source = (root / 'ios-app/Apps/SelfInstallIdentity44.swift').read_text()
source += r'''
let fm = FileManager.default
let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tmp) }
func app(_ name: String, _ ids: [String: String]) throws -> URL {
    let root = tmp.appendingPathComponent(name + ".app")
    for (path, id) in ids {
        let node = path.isEmpty ? root : root.appendingPathComponent(path)
        try fm.createDirectory(at: node, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
        try data.write(to: node.appendingPathComponent("Info.plist"))
    }
    return root
}
func mustFail(_ f: () throws -> Void) {
    do { try f(); fatalError("accepted unsafe identity") } catch {}
}
let actual = ["": "com.alaa.mirsa.OLDTEAM", "PlugIns/Widget.appex": "com.alaa.mirsa.widget.OLDTEAM"]
let running = try app("running", actual)
let incoming = try app("incoming", ["": "com.alaa.mirsa", "PlugIns/Widget.appex": "com.alaa.mirsa.widget"])
let widgetInfo = incoming.appendingPathComponent("PlugIns/Widget.appex/Info.plist")
var widget = try PropertyListSerialization.propertyList(from: Data(contentsOf: widgetInfo), options: [], format: nil) as! [String: Any]
widget["NSExtension"] = ["NSExtensionContainingAppBundleIdentifier": "com.alaa.mirsa"]
widget["arbitrary"] = "com.alaa.mirsa"
try PropertyListSerialization.data(fromPropertyList: widget, format: .binary, options: 0).write(to: widgetInfo)
try SelfInstallIdentity44.prepare(copy: incoming, running: running, runningID: actual[""], setup: false, team: "NEWTEAM")
precondition(try SelfInstallIdentity44.inventory(incoming) == actual)
let mappedWidget = try PropertyListSerialization.propertyList(from: Data(contentsOf: widgetInfo), options: [], format: nil) as! [String: Any]
precondition((mappedWidget["NSExtension"] as? [String: String])?["NSExtensionContainingAppBundleIdentifier"] == actual[""])
precondition(mappedWidget["arbitrary"] as? String == "com.alaa.mirsa")
let missing = try app("missing", ["": "com.alaa.mirsa"])
mustFail { try SelfInstallIdentity44.prepare(copy: missing, running: running, runningID: actual[""], setup: false, team: nil) }
let renamed = try app("renamed", ["": "com.alaa.mirsa", "PlugIns/Other.appex": "com.alaa.mirsa.widget"])
mustFail { try SelfInstallIdentity44.prepare(copy: renamed, running: running, runningID: actual[""], setup: false, team: nil) }
mustFail { try SelfInstallIdentity44.prepare(copy: incoming, running: running, runningID: "com.wrong", setup: false, team: nil) }
mustFail { try SelfInstallIdentity44.prepare(copy: incoming, running: running, runningID: nil, setup: false, team: nil) }
let fresh = try app("fresh", ["": "com.alaa.mirsa", "PlugIns/Widget.appex": "com.alaa.mirsa.widget"])
try SelfInstallIdentity44.prepare(copy: fresh, running: running, runningID: nil, setup: true, team: "NEWTEAM")
let freshIDs = try SelfInstallIdentity44.inventory(fresh)
precondition(freshIDs[""] == "com.alaa.mirsa.NEWTEAM")
precondition(freshIDs["PlugIns/Widget.appex"] == "com.alaa.mirsa.NEWTEAM.widget")
mustFail { try SelfInstallIdentity44.prepare(copy: fresh, running: running, runningID: nil, setup: true, team: nil) }
let after = try SelfInstallIdentity44.inventory(running)
precondition(after == actual)
print("PASS production Swift identity preparation: exact old suffix, non-prefix nested ID, missing/renamed fail, main mismatch/nil fail, Setup suffix, running input untouched")
'''
# Throwing calls must execute outside precondition autoclosures.
source = source.replace('precondition(try SelfInstallIdentity44.inventory(incoming) == actual)', 'let prepared = try SelfInstallIdentity44.inventory(incoming)\nprecondition(prepared == actual)')
apps = (root / 'ios-app/Apps/AppsStore.swift').read_text().split('func installSelf(')[1].split('/// Turn the raw')[0]
assert 'explicitIntent: selfIntent' in apps and 'Self.isSetupMode ? "setupInstall45" : (source == nil ? (returnWhenAccepted ? "selfRenew60" : "selfRenew54") : "updateInstall")' in apps
assert 'SideloadService.uninstall' not in apps
assert 'info["CFBundleIdentifier"] = "com.alaa.mirsa"' not in apps
with tempfile.TemporaryDirectory() as d:
    main = Path(d)/'main.swift'
    main.write_text(source)
    binary = Path(d)/'test'
    subprocess.run([os.environ.get('SWIFTC', 'swiftc'), '-swift-version', '5', str(main), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
