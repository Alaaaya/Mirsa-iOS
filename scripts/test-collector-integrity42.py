#!/usr/bin/env python3
"""Executes production verifier on immutable, thinned and codesign-resigned assets."""
from pathlib import Path
import os, subprocess, tempfile, hashlib
root=Path(__file__).resolve().parents[1]
source=(root/"ios-app/Apps/SigningAddons.swift").read_text()
helper=source[source.index("enum SigningCollectorIntegrity"):source.index("enum SigningAddonsText")]
asset=root/"ios-app/InspectorAssets/MirsaInspector.dylib"
assert hashlib.sha256(asset.read_bytes()).hexdigest()=="4a257e6cb32d841905c6b96a323bea4eef9ec85892b310bd863fd0397697b751"
swift=r"""
import Foundation
import CryptoKit
enum RuntimeOriginalIPA { static func diagnosticLine(_ line:String) {} }
enum SigningAddons { static var invalidAsset: Error { NSError(domain:"IntegrityFixture",code:1) } }
"""+helper+r"""
func expectReject(_ data: Data) {
 do { try SigningCollectorIntegrity.verify(data); preconditionFailure("corrupt code accepted") } catch {}
}
func put64(_ data: inout Data, _ at: Int, _ value: UInt64) {
 for i in 0..<8 { data[at+i] = UInt8(truncatingIfNeeded: value >> (i*8)) }
}
func putBE32(_ data: inout Data, _ at: Int, _ value: UInt32) {
 for i in 0..<4 { data[at+i] = UInt8(truncatingIfNeeded: value >> (24-i*8)) }
}
func readBE32(_ data: Data, _ at: Int) -> Int { data[at..<at+4].reduce(0) { ($0 << 8) | Int($1) } }
let root=URL(fileURLWithPath:CommandLine.arguments[1])
let original=try Data(contentsOf: root.appendingPathComponent("original.dylib"))
try SigningCollectorIntegrity.verify(original)
for name in ["thin.dylib","resigned-thin.dylib"] {
 try SigningCollectorIntegrity.verify(Data(contentsOf: root.appendingPathComponent(name)))
}
var changed=original; changed[4000] ^= 1; expectReject(changed)
changed=original; changed[2568+48] = 0xff
for i in 1..<8 { changed[2568+48+i] = 0xff }
expectReject(changed) // formerly overflowing UInt64.max before validation
changed=original; changed[4] ^= 1; expectReject(changed) // wrong CPU type
changed=original; changed.append(0xff); expectReject(changed) // unverified trailing bytes
changed=original; put64(&changed,2568+32,UInt64.max); expectReject(changed) // excessive VM
changed=original; putBE32(&changed,98832+8,UInt32.max); expectReject(changed) // slot count
changed=original; putBE32(&changed,98832+16,0); expectReject(changed) // slot offset inside index
let firstBlob=readBE32(original,98832+16)
changed=original; putBE32(&changed,98832+firstBlob+4,UInt32.max); expectReject(changed) // slot size past envelope
for count in [0,1,7,8,47,48,4096,16384,98832] { expectReject(Data(original.prefix(count))) }
// Truncation and malformed code signature magic cannot pass canonical allowlist.
changed=original; changed[98832] ^= 1; expectReject(changed)
print("PASS production collector verifier thin/resigned, changed code, overflow, malformed ranges and signature rejection")
"""
with tempfile.TemporaryDirectory() as t:
 t=Path(t);(t/"main.swift").write_text(swift)
 import shutil
 shutil.copy2(asset,t/"original.dylib")
 shutil.copy2(asset,t/"thin.dylib")
 shutil.copy2(t/"thin.dylib",t/"resigned-thin.dylib")
 subprocess.run(["codesign","--force","--sign","-","--identifier","com.alaa.mirsa.collector-integrity-fixture",str(t/"resigned-thin.dylib")],check=True)
 sdk=os.environ.get("SWIFTC_SDK") or os.environ.get("SDKROOT") or ""
 if not sdk:
  sdk=subprocess.check_output(["xcrun","--show-sdk-path"],text=True).strip()
 swift_cmd=[os.environ.get("SWIFTC","swiftc")]+(["-sdk",sdk] if sdk else [])+["-swift-version","5",str(t/"main.swift"),"-o",str(t/"test")]
 subprocess.run(swift_cmd,check=True)
 subprocess.run([str(t/"test"),str(t)],check=True)
