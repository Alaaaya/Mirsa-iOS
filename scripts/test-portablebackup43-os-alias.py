#!/usr/bin/env python3
"""Native macOS alias regression, or Linux --linux-layout isolated /var model.
Linux mode changes only the Apple compile-time branch and temporary URL provider.
No host /var mutation. Requires an existing compiler and sudo chroot.
Optional --baseline-core FILE proves the pre-fix checkedRoot failure.
"""
import argparse, os, pathlib, shutil, subprocess, tempfile
p=argparse.ArgumentParser()
p.add_argument('--linux-layout', action='store_true')
p.add_argument('--baseline-core', type=pathlib.Path)
a=p.parse_args()
root=pathlib.Path(__file__).resolve().parents[1]
core=(root/'ios-app/Apps/PortableBackup43Core.swift').read_text()
driver=(root/'scripts/test-portablebackup43-core.py').read_text()
alias=driver[driver.index('// The physical /private/var'):driver.index('print("PASS \\(checks) production portable backup checks")')]
prefix=r'''
var checks=0
func require(_ v:@autoclosure () throws -> Bool) rethrows { let value=try v(); precondition(value); checks += 1 }
func fails(_ f:() throws -> Void) { do { try f(); fatalError("accepted invalid") } catch {checks += 1} }
func checkpoint(_ s:String) { print(s) }
func digest(_ d:Data)->String { String(repeating:"0",count:64) }
let fm=FileManager.default
let base=URL(fileURLWithPath:"/private/var/tmp/alias-driver")
try fm.createDirectory(at:base,withIntermediateDirectories:true)
defer {try? fm.removeItem(at:base)}
let source=base.appendingPathComponent("source"), outside=base.appendingPathComponent("outside")
for u in [source,outside] {try fm.createDirectory(at:u,withIntermediateDirectories:true)}
func put(_ r:URL,_ p:String,_ d:Data)throws {let u=r.appendingPathComponent(p);try fm.createDirectory(at:u.deletingLastPathComponent(),withIntermediateDirectories:true);try d.write(to:u)}
try put(source,"nested/file.txt",Data("source".utf8))
try put(outside,"outside.txt",Data("outside".utf8))
'''
# UUID needs /dev/urandom, unavailable in a minimal non-mounted chroot. Stable output
# names are sufficient because each run gets a new empty jail.
alias=alias.replace('UUID().uuidString','String(checks)')
with tempfile.TemporaryDirectory(prefix='portable43-alias-layout-') as temporary:
    t=pathlib.Path(temporary)
    versions=[('corrected',core)]
    if a.baseline_core: versions.insert(0,('original',a.baseline_core.read_text()))
    for name,production in versions:
        if a.linux_layout:
            production=production.replace('os(macOS)','os(Linux)')
            production=production.replace('fm.temporaryDirectory','URL(fileURLWithPath:"/var/tmp")')
        # Baseline has no new relativePath API. Prove its original guard fails
        # before compiling the newly added assertions.
        fixture=prefix+alias+'\nprint("PASS \\(checks) OS alias checks")\n'
        if name=='original':
            fixture=prefix+'''
do { try PortableBackup43.checkedRoot(source); fatalError("baseline unexpectedly accepted physical root") }
catch { print("PROVEN original physical-root checkedRoot failure: \\(error)") }
'''
        swift=t/'main.swift';swift.write_text(production+fixture)
        binary=t/name
        subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5','-D','PORTABLE43_ALIAS_LAYOUT',str(swift),'-o',str(binary)],check=True)
        if not a.linux_layout:
            subprocess.run([str(binary)],check=True);continue
        jail=t/(name+'-jail')
        (jail/'private/var/tmp').mkdir(parents=True)
        (jail/'tmp').mkdir()
        (jail/'var').symlink_to('private/var')
        shutil.copy(binary,jail/name)
        for line in subprocess.check_output(['ldd',str(binary)],text=True).splitlines():
            for word in line.split():
                if word.startswith('/'):
                    dep=pathlib.Path(word);target=jail/word.lstrip('/')
                    target.parent.mkdir(parents=True,exist_ok=True);shutil.copy(dep,target)
        try:
            subprocess.run(['sudo','-n','chroot',str(jail),'/'+name],check=True)
        finally:
            # chroot-created fixture files are root-owned.
            subprocess.run(['sudo','-n','rm','-rf',str(jail)],check=True)
