#!/usr/bin/env python3
"""Run production compression settings and preserve native signing security gates."""
import argparse,os,pathlib,subprocess,tempfile
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument("--source-only", action="store_true", help="Run source contracts only; native Swift execution remains mandatory in CI")
args=parser.parse_args()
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
if not args.source_only:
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
assert 'validate_zip(zip)?' in rust
assert 'checked_write_hashed(&mut f, &out, size, mode, IPA_FILE_LIMIT)?' in rust
signer=(ROOT/'ios-app/Apps/PersonalCertificateView.swift').read_text()
assert 'let sourceComponents = try sourceComponentHashes ?? PersonalInjectionProof.componentHashes(options)' in signer
assert 'guard try PersonalInjectionProof.componentHashes(options) == sourceComponents' in signer
assert 'translationProgress: translationSink, sourceComponentHashes: hashes' in signer
for gate in ['PersonalInjectionProof.capture','PersonalInjectionProof.verify(injectionProof','PersonalInjectionProof.verifyPacked',
             'PersonalInjectionProof.record','SigningAddons.verifyPacked','LiveEditSigning.verifyPacked',
             'RuntimeOriginalIPA.pin(ipa)','"strict_profile": options.strictProfile','"operation": "personal_sign"']:
 assert gate in signer,gate
print('PASS STORE bridge, bounded CRC extraction and required signing proof contracts')

# Fresh preparation pins the digest of the held native snapshot BEFORE extraction.
# The legacy pathname-based extract_for_repack is not the production Swift path.
prepare=signer[signer.index('    static func prepare('):signer.index('    static func exportConfigurationOnly(')]
ordered=[
 'let capture = try IPAEditorService.captureOriginal(ipa)',
 'defer { try? IPAEditorService.run("release_capture", input: ipa, captureID: capture.id) }',
 'try RuntimeOriginalIPA.acceptCapturedDigest(capture.digest, for: ipa)',
 'let originalSHA = capture.digest',
 'try IPAEditorService.run("extract_captured", input: ipa, output: root, expectedSHA256: originalSHA, captureID: capture.id)',
]
positions=[prepare.index(gate) for gate in ordered]
assert positions == sorted(positions), "Pin must authorize the exact capture before stage extraction"
assert 'request["capture_id"] = captureID' in bridge and 'request["expected_sha256"] = expectedSHA256' in bridge
assert 'al_ipa_capture($0)' in bridge and 'result["ok"] as? Bool == true' in bridge
assert 'result["capture_id"] as? String' in bridge and 'result["sha256"] as? String' in bridge
pin=(ROOT/'ios-app/Apps/RuntimeArabicTranslation.swift').read_text()
for gate in ['O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC', '(st.st_mode & S_IFMT) == S_IFREG',
             'st.st_size <= limit', 'limit: 128', 'data.count <= 128',
             'actual.utf8.count == 64', 'O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC',
             'guard errno == EEXIST, try readPin(sidecar) == actual',
             'try handle.synchronize()', 'guard try readPin(sidecar) == actual']:
 assert gate in pin, gate
assert 'guard originalSHA == cached.originalSHA' in signer, "Consent retry must re-pin the original"
for gate in ['"extract_captured" => extract_captured(consume_capture(&r.capture_id)?',
             '"release_capture" => consume_capture(&r.capture_id)',
             'fn extract_captured(capture: OriginalCapture',
             '!capture.digest.eq_ignore_ascii_case(expected_sha256)',
             'let OriginalCapture { snapshot, bytes, .. } = capture',
             'validate_central_records(&mut central_reader, &mut zip)?',
             'extract_archive(&mut zip, dest, false, true)?',
             'c.created.elapsed() < Duration::from_secs(120)',
             'q.remove(i)', 'libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC']:
 assert gate in rust, gate
extract=rust[rust.index('fn extract_captured('):rust.index('// zip 2.4.2')]
assert extract.index('!capture.digest.eq_ignore_ascii_case(expected_sha256)') < extract.index('extract_archive(')
assert 'open_original(' not in extract, "Extraction must never reopen the original pathname"

assert 'zip.raw_copy_file_touch' in rust and 'count == entry.size && hash == entry.hash' in rust
assert 'tempfile::tempfile()' in rust and 'SHA256 mismatch' in rust
print("PASS private CRC-validated snapshot receipt and current-byte hash raw-copy contracts")
