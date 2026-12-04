#!/usr/bin/env python3
"""Compile the REAL flash-path normalizer, exercise original Cloudz binary metadata.
The filesystem manifest is a test-only byte snapshot, not the privileged installer.
No device, lease, gallery or signing behavior is simulated as passing.
"""
import base64, copy, json, os, pathlib, plistlib, shutil, subprocess, tempfile
R = pathlib.Path(__file__).resolve().parents[2]
SWIFTC = os.environ.get("SWIFTC") or shutil.which("swiftc")
if not SWIFTC:
    raise SystemExit("swiftc required, no skipped success")
fixture = json.loads((R/"tests/fixtures/cloudz-linked-identities.json").read_text())
raw = "com.apple.posterkit.provider.descriptor.identifier"
suggestion = "com.apple.posterkit.provider.identifierURL.suggestionMetadata.plist"
wall = next(k for k in fixture if k.endswith("/Wallpaper.plist"))
info = next(k for k in fixture if k.endswith(".userInfo"))
def mutate(entries, key, operation):
    value = plistlib.loads(base64.b64decode(entries[key]))
    operation(value)
    entries[key] = base64.b64encode(plistlib.dumps(value, fmt=plistlib.FMT_BINARY)).decode()
cases = [("original-cloudz", fixture, "preserve")]
def case(name, fn):
    entries = copy.deepcopy(fixture); fn(entries); cases.append((name, entries, "reject"))
case("wrong-linked-id", lambda x: mutate(x,suggestion,lambda a:a["$objects"].__setitem__(4,"50757.DYNAMIC")))
case("dangling-uid", lambda x: mutate(x,suggestion,lambda a:a["$top"].__setitem__("root",plistlib.UID(999))))
case("wrong-provider", lambda x: mutate(x,suggestion,lambda a:a["$objects"].__setitem__(5,"unrelated.provider")))
case("wrong-nested-asset", lambda x: mutate(x,wall,lambda a:a["assets"]["lockAndHome"]["default"].__setitem__("identifier",50757)))
case("missing-nested-identity", lambda x: mutate(x,wall,lambda a:a["assets"]["lockAndHome"]["default"].pop("identifier")))
case("wrong-filename", lambda x: mutate(x,info,lambda a:a.__setitem__("wallpaperRepresentingFileName","50757.wallpaper")))
case("wrong-top-level", lambda x: mutate(x,wall,lambda a:a.__setitem__("identifier",50757)))
def broken_owned(x):
    x[raw]=base64.b64encode(b"50757").decode()
    mutate(x,info,lambda a:a.__setitem__("wallpaperRepresentingIdentifier",50757))
    mutate(x,wall,lambda a:a.__setitem__("identifier",50757))
case("previous-broken-owned-copy",broken_owned)
case("unsupported-archive",lambda x:mutate(x,suggestion,lambda a:a.__setitem__("$archiver","unsupported")))
case("duplicate-suggestion",lambda x:x.__setitem__("other/"+suggestion,x[suggestion]))
case("oversize-suggestion",lambda x:x.__setitem__(suggestion,base64.b64encode(b"x"*262145).decode()))
numeric=copy.deepcopy(fixture); numeric.pop(suggestion); cases.append(("numeric-only-template",numeric,"numeric"))
main = r'''
import Foundation
enum PosterBoardStore {
 static func failure(_ text: String) -> NSError { NSError(domain:"OfflineTest",code:1,userInfo:[NSLocalizedDescriptionKey:text]) }
 static func manifest(_ root: URL) throws -> [String: String] {
  var out: [String:String] = [:]
  for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys:[.isRegularFileKey])! {
   if try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true {
    out[String(url.path.dropFirst(root.path.count+1))] = try Data(contentsOf:url).base64EncodedString()
   }
  }
  return out
 }
}
let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: root,withIntermediateDirectories:true)
defer { try? FileManager.default.removeItem(at:root) }
let entries=try JSONDecoder().decode([String:String].self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
for (path,b64) in entries {
 let url=root.appendingPathComponent(path)
 try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
 try Data(base64Encoded:b64)!.write(to:url)
}
let expectation=CommandLine.arguments[2]
let before=try PosterBoardStore.manifest(root)
var rejected=false
do {
 let changed=try MirsaPosterNormalize.normalize(source:root,packageRoot:root,identifier:50757)
 let after=try PosterBoardStore.manifest(root)
 if expectation == "preserve" {
  precondition(changed.isEmpty && before == after)
  try MirsaPosterNormalize.validateCoherence(source:root)
 } else if expectation == "numeric" {
  precondition(changed.count == 3)
  precondition(Set(before.keys) == Set(after.keys))
  precondition(Set(before.keys.filter { before[$0] != after[$0] }) == changed)
  let raw=try String(contentsOf:root.appendingPathComponent(MirsaPosterNormalize.rawName),encoding:.utf8)
  precondition(raw == "50757")
  let wp=after.keys.first { $0.hasSuffix("/Wallpaper.plist") }!
  let dict=try PropertyListSerialization.propertyList(from:Data(contentsOf:root.appendingPathComponent(wp)),format:nil) as! [String:Any]
  precondition(dict["identifier"] as? Int == 50757)
  let assets=dict["assets"] as! [String:Any]
  let lock=assets["lockAndHome"] as! [String:Any]
  precondition((lock["default"] as! [String:Any])["identifier"] as? Int == 7400)
 } else { fatalError("Invalid metadata was accepted") }
} catch {
 guard expectation == "reject" else { throw error }
 let after=try PosterBoardStore.manifest(root)
 precondition(before == after, "Rejected package was changed")
 rejected=true
}
if expectation == "reject" { precondition(rejected) }
print("PASS",URL(fileURLWithPath:CommandLine.arguments[1]).lastPathComponent)
'''
with tempfile.TemporaryDirectory(prefix="cloudz-normalize-") as d:
    d=pathlib.Path(d); (d/"main.swift").write_text(main)
    subprocess.run([SWIFTC,"-swift-version","5",str(R/"ios-app/MirsaPosterNormalize.swift"),str(d/"main.swift"),"-o",str(d/"test")],check=True)
    for name,entries,expectation in cases:
        p=d/(name+".json"); p.write_text(json.dumps(entries))
        subprocess.run([str(d/"test"),str(p),expectation],check=True)
# Scoped routing/repair assertions complement, and do NOT replace, runtime tests.
engine=(R/"ios-app/TendiesEngine.swift").read_text().split("public func flashTendies(",1)[1]
assert "MirsaPosterNormalize.normalize(source: descriptor.url" in engine
assert "confirmedCoherentInstalled(record, lease: lease)" in engine
journal=(R/"ios-app/MirsaWallpaperJournal.swift").read_text().split("static func confirmedCoherentInstalled(",1)[1].split("/// Called only",1)[0]
assert journal.index("isConfirmedInstalled(record, node: first)") < journal.index("validateCoherence(source: target)")
assert "grantTree(record, lease: lease)" in journal and "isConfirmedInstalled(record, node: second)" in journal
assert "nothing overwritten or deleted" in journal
assert "removeItem" not in journal and "copyExclusive" not in journal
print(f"{len(cases)} actual-normalizer runtime cases PASS; scoped flash/journal guards PASS")

# Compile and execute the actual five normalization XCTest methods with the same
# byte-snapshot stub. This is a focused Foundation harness, not the UIKit suite.
ownership=(R/"tests/MirsaWallpaperOwnershipTests.swift").read_text()
helpers=ownership.split("    private func temporaryRoot()",1)[1].split("    func testPersistentEvidence",1)[0]
helpers="    private func temporaryRoot()"+helpers
names=["testNormalizeChangesOnlyThreeTopLevelFieldsWithFreshTimesAndOriginalPermissions",
       "testActualNormalizerPreservesLinkedPackageAndRejectsBrokenOwnedIdentity",
       "testNormalizeAcceptsArbitraryAgreedNumericIdentityAndRejectsContradictionsBeforeWrites",
       "testNormalizeRejectsEscapeAndInvalidIdentityWithoutWritesAndSkipsContainerPackages",
       "testFlatDescriptorArchiveRootIsSupported"]
methods=[]
for name in names:
    fragment=ownership.split("    func "+name+"()",1)[1]
    methods.append("    func "+name+"()"+fragment.split("    func ",1)[0])
xmain=main.split("let root=",1)[0]+"\nimport XCTest\nfinal class FocusedNormalizerTests: XCTestCase {\n"
xmain+='    private let provider = "com.apple.WallpaperKit.CollectionsPoster"\n'+helpers+"".join(methods)+"}\n"
xmain+="XCTMain([testCase(["+",".join('("'+n+'", FocusedNormalizerTests.'+n+')' for n in names)+"])])\n"
with tempfile.TemporaryDirectory(prefix="cloudz-xctest-") as d:
    d=pathlib.Path(d); (d/"main.swift").write_text(xmain)
    subprocess.run([SWIFTC,"-swift-version","5",str(R/"ios-app/MirsaPosterNormalize.swift"),str(d/"main.swift"),"-o",str(d/"test")],check=True)
    subprocess.run([str(d/"test")],check=True)
