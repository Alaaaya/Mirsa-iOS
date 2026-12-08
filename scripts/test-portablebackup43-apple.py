#!/usr/bin/env python3
"""Native macOS CryptoKit runtime checks. Requires Apple SDK; no crypto mocks/fallback."""
import sys, pathlib, subprocess, tempfile
if sys.platform != 'darwin':
 print('SKIP: requires native Apple SDK and CryptoKit runtime',file=sys.stderr);sys.exit(77)
root=pathlib.Path(__file__).resolve().parents[1]
source='\n'.join((root/'ios-app/Apps'/n).read_text() for n in ['PortableBackup43Core.swift','PortableBackup43Recovery.swift'])
test=r'''
var checks=0
func require(_ value: @autoclosure () throws -> Bool) rethrows { let result=try value();precondition(result);checks += 1 }
func fails(_ body: () throws -> Void) { do { try body();fatalError("unexpected acceptance") } catch { checks += 1 } }
let original=Data("test-only certificate payload, never a user key".utf8)
let first=try PortableBackup43Recovery.seal(original),second=try PortableBackup43Recovery.seal(original)
try require(PortableBackup43Recovery.open(first.envelope,recoveryCode:first.recoveryCode)==original)
require(first.envelope != second.envelope && first.recoveryCode != second.recoveryCode)
fails { _ = try PortableBackup43Recovery.open(first.envelope,recoveryCode:second.recoveryCode) }
fails { _ = try PortableBackup43Recovery.open(first.envelope,recoveryCode:"bad") }
fails { _ = try PortableBackup43Recovery.open(first.envelope,recoveryCode:String(repeating:"-",count:100000)) }
fails { _ = try PortableBackup43Recovery.seal(Data()) }
fails { _ = try PortableBackup43Recovery.seal(Data(repeating:0,count:PortableBackup43Recovery.maxPlaintext+1)) }
let envelope=try JSONDecoder().decode(PortableBackup43Recovery.Envelope.self,from:first.envelope)
var corrupt=envelope.sealed;corrupt[corrupt.count-1] ^= 1
let bad=try JSONEncoder().encode(PortableBackup43Recovery.Envelope(version:1,salt:envelope.salt,sealed:corrupt))
fails { _ = try PortableBackup43Recovery.open(bad,recoveryCode:first.recoveryCode) }
let wrongVersion=try JSONEncoder().encode(PortableBackup43Recovery.Envelope(version:2,salt:envelope.salt,sealed:envelope.sealed))
fails { _ = try PortableBackup43Recovery.open(wrongVersion,recoveryCode:first.recoveryCode) }
let wrongSalt=try JSONEncoder().encode(PortableBackup43Recovery.Envelope(version:1,salt:Data(repeating:0,count:16),sealed:envelope.sealed))
fails { _ = try PortableBackup43Recovery.open(wrongSalt,recoveryCode:first.recoveryCode) }
let malformed=try JSONEncoder().encode(PortableBackup43Recovery.Envelope(version:1,salt:Data(),sealed:envelope.sealed))
fails { _ = try PortableBackup43Recovery.open(malformed,recoveryCode:first.recoveryCode) }
require(!String(data:first.envelope,encoding:.utf8)!.contains(first.recoveryCode))
require(!String(data:first.envelope,encoding:.utf8)!.contains("test-only"))
print("PASS \(checks) native CryptoKit recovery envelope checks")
'''
with tempfile.TemporaryDirectory() as d:
 p=pathlib.Path(d);(p/'main.swift').write_text(source+'\n'+test)
 subprocess.run(['xcrun','swiftc',str(p/'main.swift'),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test')],check=True)
