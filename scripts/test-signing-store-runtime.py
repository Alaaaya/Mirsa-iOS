#!/usr/bin/env python3
"""Run production compression settings and preserve native signing security gates."""
import os,pathlib,subprocess,tempfile
ROOT=pathlib.Path(__file__).resolve().parents[1]
settings=(ROOT/'ios-app/Apps/MirsaSigningSettings.swift').read_text()
checks=r'''
let saved = UserDefaults.standard.string(forKey: MirsaSigningSettings.compressionLevelKey)
UserDefaults.standard.removeObject(forKey: MirsaSigningSettings.compressionLevelKey)
precondition(MirsaSigningSettings.compressionLevel == .fast)
precondition(MirsaSigningSettings.compressionLevel.rustLevel == 0)
precondition(MirsaCompressionLevel.standard.rustLevel == 6)
precondition(MirsaCompressionLevel.maximum.rustLevel == 9)
MirsaSigningSettings.compressionLevel = .standard
precondition(MirsaSigningSettings.compressionLevel.rustLevel == 6)
MirsaSigningSettings.compressionLevel = .maximum
precondition(MirsaSigningSettings.compressionLevel.rustLevel == 9)
MirsaSigningSettings.compressionLevel = .fast
precondition(MirsaSigningSettings.compressionLevel.rustLevel == 0)
if let saved { UserDefaults.standard.set(saved, forKey: MirsaSigningSettings.compressionLevelKey) }
else { UserDefaults.standard.removeObject(forKey: MirsaSigningSettings.compressionLevelKey) }
print("PASS production STORE default and explicit deflate settings")
'''
with tempfile.TemporaryDirectory() as tmp:
 p=pathlib.Path(tmp); source=p/'main.swift'; binary=p/'test'
 source.write_text('import Foundation\nfunc tr(_ en:String,_ ar:String)->String{en}\n'+settings+'\n'+checks)
 subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5',str(source),'-o',str(binary)],check=True)
 subprocess.run([str(binary)],check=True)
bridge=(ROOT/'ios-app/Apps/IPAEditorService.swift').read_text()
assert 'request["store_entries"] = level == 0' in bridge
assert 'compressionLevel ?? MirsaSigningSettings.compressionLevel.rustLevel' in bridge
rust=(ROOT/'rust-core/src/ipa_editor.rs').read_text()
assert 'if r.store_entries { 0 } else if r.compression_level == 0 { 6 }' in rust
assert 'let stored = level == 0 || is_stored_media' in rust
assert 'out.flush().map_err(err)?;' in rust
assert 'reader.by_ref().take(size + 1)' in rust
assert 'validate_zip(&mut zip)?' in rust
assert 'checked_write_limit(&mut f, &out, size, mode, IPA_FILE_LIMIT)?' in rust
signer=(ROOT/'ios-app/Apps/PersonalCertificateView.swift').read_text()
assert 'let sourceComponents = try sourceComponentHashes ?? PersonalInjectionProof.componentHashes(options)' in signer
assert 'guard try PersonalInjectionProof.componentHashes(options) == sourceComponents' in signer
assert 'translationProgress: translationSink, sourceComponentHashes: hashes' in signer
for gate in ['PersonalInjectionProof.capture','PersonalInjectionProof.verifyPackedApp(finalApp, app: app, snapshot: injectionProof','PersonalInjectionProof.verifyPacked',
             'PersonalInjectionProof.record','SigningAddons.verifyPacked','LiveEditSigning.verifyPacked',
             'RuntimeOriginalIPA.pin(ipa)','"strict_profile": options.strictProfile','"operation": "personal_sign"']:
 assert gate in signer,gate
print('PASS STORE bridge, bounded CRC extraction and required signing proof contracts')

# The .59 signing optimization moved the workspace proof to both final archive
# branches. Assert the actual call chain, not the obsolete pre-pack invocation.
full = signer[signer.index('if needsFullPackedProof {'):signer.index('// Keep the authorized inspector')]
assert 'PersonalInjectionProof.verifyPackedApp(finalApp, app: app, snapshot: injectionProof)' in full
assert 'PersonalInjectionProof.verifyPacked(output, app: app, snapshot: injectionProof)' in full
packed = signer[signer.index('static func verifyPacked('):signer.index('/// One prepared app kept')]
assert 'try verifyPackedApp(packed, app: app, snapshot: snapshot)' in packed
assert 'try SelectiveInjectionProof.verify(' in packed
proof = (ROOT/'ios-app/Apps/SelectiveInjectionProof.swift').read_text()
for gate in ['guard signedHash == packedHash', 'packedHash != expected', 'try loads(packed) != expected']:
 assert gate in proof, gate
print('PASS final-archive injection proof still verifies original resources and dependency loads')
