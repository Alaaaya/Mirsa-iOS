#!/usr/bin/env python3
"""Execute the production host's aggregate pre-write budget with the real core."""
import os, pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[1]
apps = root / 'ios-app/Apps'
s = (apps / 'PortableBackup43NativeHost.swift').read_text()
start = s.index('            var snapshotBytes = 0, snapshotFiles = 0')
end = s.index('            for root in roots.values {', start)
helper = s[start:end]
test = r'''
var checks = 0
func rejects(_ action: () throws -> Void) { do { try action(); fatalError("accepted oversized snapshot") } catch { checks += 1 } }
func expect(_ value: Bool) { precondition(value); checks += 1 }
try consume(PortableBackup43.maxFile)
expect(snapshotBytes == PortableBackup43.maxFile && snapshotFiles == 1)
rejects { try consume(PortableBackup43.maxFile + 1) }
rejects { try consume(-1) }
try consume(PortableBackup43.maxFile); try consume(PortableBackup43.maxFile); try consume(PortableBackup43.maxFile)
expect(snapshotBytes == PortableBackup43.maxTotal)
rejects { try consume(1) }
expect(snapshotBytes == PortableBackup43.maxTotal && snapshotFiles == 4)
snapshotBytes = 0; snapshotFiles = 0
for _ in 0..<PortableBackup43.maxEntries { try consume(0) }
rejects { try consume(0) }
expect(snapshotFiles == PortableBackup43.maxEntries)
print("PASS \(checks) production host aggregate pre-write budget checks")
'''
with tempfile.TemporaryDirectory(prefix='native-budget43-') as d:
    d = pathlib.Path(d)
    (d/'main.swift').write_text((apps/'PortableBackup43Core.swift').read_text()+'\n'+helper+'\n'+test)
    subprocess.run([os.environ.get('SWIFTC', 'swiftc'),str(d/'main.swift'),'-o',str(d/'test')],check=True)
    subprocess.run([str(d/'test')],check=True)
