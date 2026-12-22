#!/usr/bin/env python3
"""Compile the real presentation boundary and verify fail-closed login ordering."""
import os, pathlib, re, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[1]
store = (root/'ios-app/Apps/AppsStore.swift').read_text()
login = store.split('func signIn(email: String, password: String) async {', 1)[1].split('    /// Re-establish', 1)[0]
assert login.count('SideloadService.login(') == 1
assert login.count('exportDeveloperSession(') == 1
assert login.index('exportDeveloperSession(') < login.index('persistOwnDeveloperSession(') < login.index('writeLogin(')
# A recovery error message mentions delete, but must not execute deletion/retry.
login_code = re.sub(r'"(?:\\.|[^"\\])*"|//[^\n]*', '', login)
assert not re.search(r'\b\w*(?:delete|retry)\w*\s*\(', login_code, re.I)
assert 'guard generation == accountGeneration' in login
assert 'MSX20' in login and 'MSX21' in login
rust = (root/'rust-core/src/sideload.rs').read_text()
assert 'captured.lock().ok()' not in rust
assert 'Err(reason) => (None, Some(reason))' in rust
project = (root/'project.yml').read_text()
assert 'MARKETING_VERSION: "2.9.15"' in project
assert 'CURRENT_PROJECT_VERSION: "8.544.67"' in project
assert 'com.alaa.mirsa' in project
source = (root/'ios-app/Apps/InstallErrorText.swift').read_text()
shim = '''\nenum MirsaDiagnosticPrivacy { static func line(_ s: String) -> String { s } }\n'''
tests = r'''
for n in 1...21 {
    let code = String(format: "MSX%02d", n)
    let raw = "Developer session save failed [\(code)]"
    for lang in ["ar", "en", "de", "kmr", "ckb"] {
        let localized = InstallErrorText.sanitize(raw, arabic: lang == "ar", languageCode: lang)
        precondition(localized.contains(code))
        precondition(!localized.contains("Developer session"))
        precondition(InstallErrorText.sanitize(localized, arabic: lang == "ar", languageCode: lang) == localized)
    }
    precondition(InstallErrorText.sanitize(raw, arabic: true).contains("نجح تسجيل الدخول إلى Apple"))
}
precondition(InstallErrorText.sessionSaveFailure("secret [MSX12]", languageCode: "ar") == nil)
precondition(InstallErrorText.sessionSaveFailure("Developer session save failed [MSX99]", languageCode: "ar") == nil)
precondition(!InstallErrorText.sanitize("Apple ID sign-in failed", arabic: true).contains("نجح تسجيل"))
print("PASS production localized diagnostics, 21 safe codes x 5 languages; auth/save separation; no replay/deletion; release guards")
'''
with tempfile.TemporaryDirectory() as d:
    p=pathlib.Path(d); (p/'main.swift').write_text(source+shim+tests)
    subprocess.run([os.environ.get('SWIFTC','swiftc'),str(p/'main.swift'),'-o',str(p/'test')],check=True)
    subprocess.run([str(p/'test')],check=True)
