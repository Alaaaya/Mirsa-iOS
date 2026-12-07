#!/usr/bin/env python3
"""Compile the exact production original-pin helper on Apple and exercise hostile sidecars."""
import pathlib, subprocess, tempfile
repo=pathlib.Path(__file__).resolve().parents[1]
s=(repo/'ios-app/Apps/RuntimeArabicTranslation.swift').read_text()
helper=s[s.index('enum RuntimeOriginalIPA {'):s.index('\n/// All filesystem edits')]
tests=r'''
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }
let ipa = root.appendingPathComponent("source.ipa")
try Data("abc".utf8).write(to: ipa)
let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
func mustReject(_ body: () throws -> Void) { do { try body(); fatalError("accepted unsafe original pin") } catch {} }
assert(try RuntimeOriginalIPA.pin(ipa) == digest)
try RuntimeOriginalIPA.acceptCapturedDigest(digest, for: ipa)
let sidecar = RuntimeOriginalIPA.manifest(for: ipa)
let originalPin = try Data(contentsOf: sidecar)
mustReject { try RuntimeOriginalIPA.acceptCapturedDigest(String(repeating:"0", count:64), for:ipa) }
assert(try Data(contentsOf:sidecar) == originalPin)
try fm.removeItem(at:sidecar)
let victim = root.appendingPathComponent("victim")
try Data("do not overwrite".utf8).write(to:victim)
try fm.createSymbolicLink(at:sidecar, withDestinationURL:victim)
mustReject { try RuntimeOriginalIPA.acceptCapturedDigest(digest, for:ipa) }
assert(try String(contentsOf:victim, encoding:.utf8) == "do not overwrite")
try fm.removeItem(at:sidecar)
try Data(repeating:65,count:129).write(to:sidecar)
mustReject { try RuntimeOriginalIPA.acceptCapturedDigest(digest, for:ipa) }
try fm.removeItem(at:sidecar)
try fm.createDirectory(at:sidecar,withIntermediateDirectories:false)
mustReject { try RuntimeOriginalIPA.acceptCapturedDigest(digest, for:ipa) }
try fm.removeItem(at:sidecar)
try Data([255,254]).write(to:sidecar)
mustReject { try RuntimeOriginalIPA.acceptCapturedDigest(digest, for:ipa) }
try fm.removeItem(at:sidecar)
// Missing parent cannot be silently accepted as a pin.
mustReject { try RuntimeOriginalIPA.acceptCapturedDigest(digest, for:root.appendingPathComponent("missing/a")) }
let link = root.appendingPathComponent("link.ipa")
try fm.createSymbolicLink(at:link,withDestinationURL:ipa)
mustReject { _ = try RuntimeOriginalIPA.pin(link) }
try Data("changed".utf8).write(to:ipa)
try RuntimeOriginalIPA.acceptCapturedDigest(digest, for:ipa)
mustReject { _ = try RuntimeOriginalIPA.pin(ipa) }
print("original-pin41 bounded FD / exclusive creation / match / mismatch / symlink / oversized / directory / invalidUTF8 / missing / changed PASS")
'''
# Swift assert has a nonthrowing autoclosure.
import re
tests=re.sub(r'assert\(try (.*?)\)',r'assert((try? \1))',tests) if False else tests
tests=tests.replace('assert(try RuntimeOriginalIPA.pin(ipa) == digest)','assert((try? RuntimeOriginalIPA.pin(ipa)) == digest)').replace('assert(try Data(contentsOf:sidecar) == originalPin)','assert((try? Data(contentsOf:sidecar)) == originalPin)').replace('assert(try String(contentsOf:victim, encoding:.utf8) == "do not overwrite")','assert((try? String(contentsOf:victim, encoding:.utf8)) == "do not overwrite")')
with tempfile.TemporaryDirectory(prefix='pin41-') as d:
    path=pathlib.Path(d)/'main.swift'
    path.write_text('import Foundation\nimport CryptoKit\nimport Darwin\nenum RuntimeTranslationError: Error { case changedOriginal }\n'+helper+'\n'+tests)
    subprocess.run(['swiftc',str(path),'-o',d+'/test-pin'],check=True)
    subprocess.run([d+'/test-pin'],check=True)
