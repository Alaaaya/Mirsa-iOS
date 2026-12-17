#!/usr/bin/env python3
"""Run production Swift FFI request builder. Requires matching Rust before shipping."""
from pathlib import Path
import os, subprocess, tempfile
root=Path(__file__).resolve().parents[1]
bridge=(root/'ios-app/Apps/IPAEditorService.swift').read_text()
signer=(root/'ios-app/Apps/PersonalCertificateView.swift').read_text()
run=bridge[bridge.index('    static func run('):bridge.index('    static func editingError(')]
stubs=r"""
import Foundation
var requests: [[String: Any]] = []
func al_ipa_editor_run(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    requests.append(try! JSONSerialization.jsonObject(with: Data(String(cString: request).utf8)) as! [String: Any])
    return strdup("{\"ok\":true}")
}
func al_string_free(_ pointer: UnsafeMutablePointer<CChar>) { free(pointer) }
enum SideloadError: Error { case message(String) }
struct InjectionPlanEntry { var json: [String: Any] { [:] } }
struct PersonalProjectOptions {
    var existingLibraryEdits: [String: String] = [:]
    var removeExtensions = false; var removeWatchApp = false; var removeAppClips = false
}
enum MirsaSigningSettings { struct Level { var rustLevel: Int64 = 0 }; static var compressionLevel = Level() }
enum RuntimeOriginalIPA {
    static func diagnosticLine(_ line: String) {}
    static func diagnosticParse<T>(stage: String, file: String, _ body: () throws -> T) rethrows -> T { try body() }
}
enum IPATweakImportText { static func error(_ message: String) -> String { message } }
enum IPAEditorService {
    static func archiveError(_ message: String) -> String { message }
    static func editingError(_ message: String) -> String { message }
"""
# Use the production collision parser now referenced by the bridge, without UI models.
collision=(root/'ios-app/Apps/ExistingLibraryPlan.swift').read_text()
collision_parser=collision[collision.index('    static func normalizedNames('):collision.index('    static func existingFrameworksEntryName(')]
collision_support='import Foundation\nenum InjectionCollisionPlan {\n'+collision_parser+'\n}\nstruct SigningCollisionError: Error { let names: [String] }\n'
checks=r"""
let source=URL(fileURLWithPath: "/tmp/untouched-input.ipa")
let workspace=URL(fileURLWithPath: "/tmp/sign-unique/archive")
let output=URL(fileURLWithPath: "/tmp/exports/signed.ipa")
try IPAEditorService.run("extract", input: source, output: workspace)
precondition(requests.last!["reuse_compressed_entries"] == nil)
try IPAEditorService.run("extract", input: source, output: workspace, reuseCompressedEntries: true)
let extract=requests.last!
precondition(extract["reuse_compressed_entries"] as? Bool == true)
try IPAEditorService.run("pack", input: workspace, output: output, reuseCompressedEntries: true)
let pack=requests.last!
precondition(pack["reuse_compressed_entries"] as? Bool == true)
precondition(extract["output"] as? String == pack["input"] as? String)
precondition(pack["store_entries"] as? Bool == true)
precondition(pack["compression_level"] as? Int == 0)
try IPAEditorService.run("pack", input: workspace, output: output, compressionLevel: 6)
precondition(requests.last!["reuse_compressed_entries"] == nil)
precondition(requests.last!["store_entries"] as? Bool == false)
precondition(requests.last!["compression_level"] as? Int == 6)
try IPAEditorService.run("extract_inspection", input: source, output: workspace, reuseCompressedEntries: true)
precondition(requests.last!["reuse_compressed_entries"] == nil)
print("PASS actual production Swift JSON paired extract/pack opt-in, identical workspace, absent legacy defaults and unchanged compression settings")
"""
with tempfile.TemporaryDirectory() as tmp:
    p=Path(tmp); s=p/'main.swift'; binary=p/'test'
    s.write_text(collision_support+stubs+run+'\n}\n'+checks)
    subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5',str(s),'-o',str(binary)],check=True)
    subprocess.run([str(binary)],check=True)
prepare=signer[signer.index('    static func prepare(ipa:'):signer.index('    private static func pack(')]
assert 'reuseCompressedEntries: Bool = false' in prepare
assert 'input: ipa, output: root, reuseCompressedEntries: reuseCompressedEntries' in prepare
sign=signer[signer.index('    static func sign(ipa:'):]
assert 'sourceComponentHashes: hashes, reuseCompressedEntries: true)' in sign
assert 'pack(root: root, options: options, reuseCompressedEntries: true)' in sign
assert '(root, app, info) = (cached.root, cached.app, cached.info)' in sign
assert 'pack(root: root, options: options, suffix: "-unsigned")' in prepare
# Proof extraction does not opt into the source snapshot registry.
proof=signer[signer.index('enum PersonalInjectionProof'):signer.index('enum PreparedSigningCache') if 'enum PreparedSigningCache' in signer else signer.index('final class PreparedSigningCache')]
assert 'reuseCompressedEntries' not in proof
rust=root/'rust-core/src/ipa_editor.rs'
text=rust.read_text() if rust.exists() else ''
if 'reuse_compressed_entries: bool' not in text:
    print('HOLD matching Rust contract absent from this worktree. Do not ship Swift flag alone.')
else:
    assert 'r.reuse_compressed_entries' in text[text.index('"extract" =>'):text.index('"extract" =>')+240]
    assert 'r.reuse_compressed_entries' in text[text.index('"pack" =>'):text.index('"pack" =>')+350]
    print('PASS Rust source routes both extract and pack flags; Rust runtime security tests remain independently required')
print('PASS cached root and fresh root paired, unsigned/config exports and proof extraction stay legacy')
