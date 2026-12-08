#!/usr/bin/env python3
"""Executes production verifier on immutable, thinned and codesign-resigned assets."""
from pathlib import Path
import os, subprocess, tempfile, hashlib
root=Path(__file__).resolve().parents[1]
source=(root/"ios-app/Apps/SigningAddons.swift").read_text()
helper=source[source.index("enum SigningCollectorIntegrity"):source.index("enum SigningAddonsText")]
asset=root/"ios-app/InspectorAssets/MirsaInspector.dylib"
assert hashlib.sha256(asset.read_bytes()).hexdigest()=="051d8415fcdd2f3bff72430c5ab215c996e11b3232aa4aea892a0ed2fc3572ca"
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
for name in ["thin.dylib","thin-arm64e.dylib","resigned-fat.dylib","resigned-thin.dylib"] {
 try SigningCollectorIntegrity.verify(Data(contentsOf: root.appendingPathComponent(name)))
}
var changed=original; changed[16384+4000] ^= 1; expectReject(changed)
changed=original; changed[16384+2568+48] = 0xff
for i in 1..<8 { changed[16384+2568+48+i] = 0xff }
expectReject(changed) // formerly overflowing UInt64.max before validation
changed=original; changed[11] ^= 1; expectReject(changed) // wrong CPU type
changed=original; changed[16383] = 0xff; expectReject(changed) // nonzero FAT padding
changed=original; changed[27] = 31; expectReject(changed) // unsupported alignment
changed=original; changed.append(0xff); expectReject(changed) // unverified trailing bytes
changed=original; changed.replaceSubrange(36..<40, with: original[16..<20]); expectReject(changed) // overlapping FAT slices
changed=original; put64(&changed,16384+2568+32,UInt64.max); expectReject(changed) // excessive VM
changed=original; putBE32(&changed,16384+98336+8,UInt32.max); expectReject(changed) // slot count
changed=original; putBE32(&changed,16384+98336+16,0); expectReject(changed) // slot offset inside index
let firstBlob=readBE32(original,16384+98336+16)
changed=original; putBE32(&changed,16384+98336+firstBlob+4,UInt32.max); expectReject(changed) // slot size past envelope
for count in [0,1,7,8,47,48,4096,16384,98336] { expectReject(Data(original.prefix(count))) }
// Truncation and malformed code signature magic cannot pass canonical allowlist.
changed=original; changed[16384+98336] ^= 1; expectReject(changed)
print("PASS production collector verifier immutable/fat/thinned/resigned, changed code, overflow, malformed ranges, padding and signature rejection")
"""
with tempfile.TemporaryDirectory() as t:
 t=Path(t);(t/"main.swift").write_text(swift)
 import shutil
 shutil.copy2(asset,t/"original.dylib")
 subprocess.run(["xcrun","lipo",str(asset),"-thin","arm64","-output",str(t/"thin.dylib")],check=True)
 subprocess.run(["xcrun","lipo",str(asset),"-thin","arm64e","-output",str(t/"thin-arm64e.dylib")],check=True)
 for src,out in [(asset,"resigned-fat.dylib"),(t/"thin.dylib","resigned-thin.dylib")]:
  shutil.copy2(src,t/out)
  subprocess.run(["codesign","--force","--sign","-","--identifier","com.alaa.mirsa.collector-integrity-fixture",str(t/out)],check=True)
 subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5",str(t/"main.swift"),"-o",str(t/"test")],check=True)
 subprocess.run([str(t/"test"),str(t)],check=True)
