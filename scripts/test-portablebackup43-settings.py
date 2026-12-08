#!/usr/bin/env python3
"""Compile and exercise production explicit preference capture and validation."""
import pathlib, os, subprocess, tempfile
root=pathlib.Path(__file__).resolve().parents[1]
source='\n'.join((root/'ios-app/Apps'/n).read_text() for n in ['PortableBackup43Core.swift','PortableBackup43Settings.swift'])
test=r'''
var checks=0
func require(_ value: @autoclosure () throws -> Bool) rethrows { let result=try value(); precondition(result); checks += 1 }
func fails(_ body: () throws -> Void) { do { try body(); fatalError("unexpected acceptance") } catch { checks += 1 } }
let suite="portable43-tests-"+UUID().uuidString, defaults=UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
defaults.set("do-not-copy",forKey:"password"); defaults.set("do-not-copy",forKey:"mirsa.authToken")
defaults.set("ar",forKey:"mirsa.appLanguage");defaults.set("standard",forKey:"mirsa.signing.compressionLevel")
defaults.set(true,forKey:"mirsa.signing.installAfterSigning")
let snapshot=PortableBackup43Settings.capture(defaults)
require(snapshot.strings.count==2 && snapshot.bools.count==1)
require(!snapshot.strings.values.contains("do-not-copy"))
try PortableBackup43Settings.validate(snapshot)
fails { try PortableBackup43Settings.validate(.init(version:2,strings:[:],bools:[:])) }
fails { try PortableBackup43Settings.validate(.init(version:1,strings:["password":"no"],bools:[:])) }
fails { try PortableBackup43Settings.validate(.init(version:1,strings:["mirsa.signing.compressionLevel":"bad"],bools:[:])) }
fails { try PortableBackup43Settings.validate(.init(version:1,strings:["mirsa.appLanguage":"bad"],bools:[:])) }
fails { try PortableBackup43Settings.validate(.init(version:1,strings:["mirsa.signing.filenameTemplate":String(repeating:"a",count:1025)],bools:[:])) }
fails { try PortableBackup43Settings.validate(.init(version:1,strings:[:],bools:["authEnabled":true])) }
let folder=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
defer { try? FileManager.default.removeItem(at:folder) }
try PortableBackup43Settings.write(to:folder,defaults:defaults)
let loaded=try PortableBackup43Settings.read(folder)
require(loaded.strings==snapshot.strings && loaded.bools==snapshot.bools)
defaults.set("de",forKey:"mirsa.appLanguage")
try PortableBackup43Settings.apply(loaded,defaults:defaults)
require(defaults.string(forKey:"mirsa.appLanguage")=="ar")
require(defaults.string(forKey:"password")=="do-not-copy")
require(defaults.string(forKey:"mirsa.authToken")=="do-not-copy")
require(defaults.object(forKey:"mirsa.signing.deleteAfterInstall")==nil)
print("PASS \(checks) production explicit settings checks")
'''
with tempfile.TemporaryDirectory() as d:
 p=pathlib.Path(d);(p/'main.swift').write_text(source+'\n'+test)
 subprocess.run([os.environ.get('SWIFTC','swiftc'),str(p/'main.swift'),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test')],check=True)
