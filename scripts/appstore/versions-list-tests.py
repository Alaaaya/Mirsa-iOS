#!/usr/bin/env python3
"""Actual row-action runtime and canonical request source checks. No Apple network."""
from pathlib import Path
import subprocess, tempfile, sys
r=Path(__file__).resolve().parents[2]
view=(r/'ios-app/Apps/AppStoreAccountView.swift').read_text()
base=subprocess.check_output(['git','show','2f15e57:ios-app/Apps/AppStoreAccountView.swift'],cwd=r,text=True)
def method(text,name):
    return text.split('    private func '+name+'(',1)[1].split('\n    private func ',1)[0]
row=method(view,'versionRow')
old=method(base,'versionRow')
# Row was restyled (gallery checkmark + selected fill). Behaviour kept: tap stores only the
# external ID, the checkmark follows chosen[key] == id, and rows lock while busy.
assert old.split('return Button {',1)[1].split('} label:',1)[0].strip() == 'chosen[key] = id; manualID[key] = ""'
assert row.split('return Button {',1)[1].split('} label:',1)[0].strip() == 'chosen[key] = id'
assert 'let on = chosen[key] == id' in row and 'if on {' in row
assert '.disabled(busy != nil)' in row and '.buttonStyle(.plain)' in row
assert 'Text(title)' in row and 'Text(subtitle)' in row
assert 'manualID' not in view and 'TextField(t("Version ID' not in view
assert 'ForEach(visible, id: \\.self)' in view
assert 'versionRow(key: key, id: id, title: versionName(app, id), subtitle: "ID \\(id)")' in view
assert 'versionRow(key: key, id: nil, title: t("Latest"' in view
assert view.index('versionRow(key: key, id: nil') < view.index('if let list = versions[key]')
assert 'versionListAttempted.insert(app.id)' in view
assert 'let ids: [String]' in method(view,'loadVersions')
assert 'client.availableVersions(app)' in method(view,'loadVersions')
d=method(view,'download')
assert 'let version = effectiveVersion(app)' in d
assert 'chosen[app.bundleID] ?? StoreLibraryModel.shared.pin(' in view
assert 'client.downloadOwnedApp(app, externalVersionID: version, expectedAccountID: selectedID)' in d
assert 'app.version' not in d and 'versionName' not in d and 'metadata[' not in d
client=(r/'ios-app/AppStore/StoreClient.swift').read_text()
# Byte parity with 2f15e57 (2026-11-12) went stale after reviewed store commits (account
# isolation, queued reservations, 9610 retry). Keep the version-list engine contract.
av=client.split('    func availableVersions(',1)[1].split('\n    }\n',1)[0]
assert '_ app: MirsaStoreApp) async throws -> [String]' in av
assert 'let run = try await beginQueued()' in av and 'defer { finishOperation() }' in av
assert 'try requiredAccount()' in av and 'try check(run)' in av
dl=client.split('    func downloadOwnedApp(',1)[1].split('\n    }\n',1)[0]
assert 'let version = try MirsaStorePolicy.version(externalVersionID)' in dl
assert 'engine.manifest(account: &owner, app: fresh, version: version)' in dl
assert 'validate(output: output, app: app, version: version)' in dl
fetch=(r/'vendor/ApplePackage/Sources/ApplePackage/Commands/StoreDownloadEndpoint+Fetch.swift').read_text()
assert '"salableAdamId": app.id' in fetch
assert 'guard fresh.id == app.id' in client
print('PASS row tap action preserved (restyled), list-only selection, automatic bounded load, Latest always visible, account-bound version engine contract, real Software.id request')
if '--source-only' in sys.argv: sys.exit()
action=row.split('return Button {',1)[1].split('} label:',1)[0]
swift='''import Foundation
struct Harness {
 var chosen: [String:String] = [:]
 mutating func select(key:String,id:String?) {
'''+action+'''
 }
}
@main struct Tests {
 static func main() {
  var h=Harness()
  let names=["885245059":"21.45.4","883790661":"21.44.1"]
  for id in names.keys {
   h.select(key:"com.google.ios.youtube",id:id)
   precondition(h.chosen["com.google.ios.youtube"] == id)
   precondition(h.chosen["com.google.ios.youtube"] != names[id])
  }
  h.select(key:"net.whatsapp.WhatsApp",id:"880000004")
  precondition(h.chosen["net.whatsapp.WhatsApp"] == "880000004")
  h.select(key:"com.google.ios.youtube",id:nil)
  precondition(h.chosen["com.google.ios.youtube"] == nil)
  precondition(h.chosen["net.whatsapp.WhatsApp"] == "880000004")
  print("PASS actual row tap preserves externalVersionID, never display string; Latest clears only selected app ID")
 }
}
'''
with tempfile.TemporaryDirectory() as d:
 p=Path(d)/'main.swift';p.write_text(swift)
 subprocess.run(['swiftc','-parse-as-library',str(p),'-o',d+'/test'],check=True)
 subprocess.run([d+'/test'],check=True)
