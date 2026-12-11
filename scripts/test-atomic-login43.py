#!/usr/bin/env python3
"""Run the actual single-record login store against an isolated native boundary."""
import os, pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[1]
# Reuse only the native boundary declarations, never the previous test's execution.
previous = (root/'scripts/test-developer-keychain42.py').read_text()
context = {'__file__': str(root/'scripts/test-developer-keychain42.py')}
exec(previous.split('checks = r')[0], context)
checks = r'''
final class Storage {
    var records: [String: Data] = [:]
    var updateStatus: OSStatus = errSecSuccess
    var addStatus: OSStatus = errSecSuccess
    var readStatus: OSStatus = errSecSuccess
    var writes: [String] = []
    var duplicateOnce = false
    var adapter: Keychain.SecurityOperations {
        .init(copy: { raw, output in
            let q = raw as! [String: Any]
            guard self.readStatus == errSecSuccess else { return self.readStatus }
            let key = q[kSecAttrAccount as String] as! String
            guard let data = self.records[key] else { return errSecItemNotFound }
            output.pointee = data as NSData
            return errSecSuccess
        }, update: { raw, changes in
            let q = raw as! [String: Any], fields = changes as! [String: Any]
            let key = q[kSecAttrAccount as String] as! String
            precondition(fields.count == 1 && fields[kSecAttrAccessible as String] == nil)
            self.writes.append(key)
            guard self.updateStatus == errSecSuccess else { return self.updateStatus }
            guard self.records[key] != nil else { return errSecItemNotFound }
            self.records[key] = fields[kSecValueData as String] as? Data
            return errSecSuccess
        }, add: { raw in
            let q = raw as! [String: Any], key = q[kSecAttrAccount as String] as! String
            self.writes.append(key)
            guard self.addStatus == errSecSuccess else { return self.addStatus }
            if self.duplicateOnce {
                self.duplicateOnce = false
                self.records[key] = try! JSONEncoder().encode(Keychain.Login(email: "race", password: "race"))
                return errSecDuplicateItem
            }
            guard self.records[key] == nil else { return errSecDuplicateItem }
            self.records[key] = q[kSecValueData as String] as? Data
            return errSecSuccess
        })
    }
}
func failure(_ status: OSStatus, _ body: () throws -> Void) {
    do { try body(); preconditionFailure("expected error") }
    catch let e as Keychain.Failure { precondition(e.status == status) }
    catch { preconditionFailure("unexpected error") }
}
let s = Storage()
precondition(try Keychain.readLogin(using: s.adapter) == nil)
s.records["appleid.email"] = Data("legacyEmail".utf8)
precondition(try Keychain.readLogin(using: s.adapter) == nil)
s.records["appleid.password"] = Data("legacyPassword".utf8)
let legacy = try Keychain.readLogin(using: s.adapter)
precondition(legacy == .init(email: "legacyEmail", password: "legacyPassword"))
precondition(s.writes.isEmpty)
try Keychain.writeLogin(email: "newEmail", password: "newPassword", using: s.adapter)
let committed = try Keychain.readLogin(using: s.adapter)
precondition(committed == .init(email: "newEmail", password: "newPassword"))
precondition(s.writes.allSatisfy { $0 == "appleid.credentials.v1" })
// Preserve every byte of the old split pair for backward compatibility.
precondition(s.records["appleid.email"] == Data("legacyEmail".utf8))
precondition(s.records["appleid.password"] == Data("legacyPassword".utf8))
let snapshot = s.records
for code: OSStatus in [-25308, -34018] {
    s.updateStatus = code
    failure(code) { try Keychain.writeLogin(email: "nextEmail", password: "nextPassword", using: s.adapter) }
    precondition(s.records == snapshot)
}
s.updateStatus = errSecSuccess
failure(errSecParam) { try Keychain.writeLogin(email: "", password: "new", using: s.adapter) }
failure(errSecParam) { try Keychain.writeLogin(email: "new", password: "", using: s.adapter) }
precondition(s.records == snapshot)
s.readStatus = -25308
failure(-25308) { _ = try Keychain.readLogin(using: s.adapter) }
s.readStatus = errSecSuccess
s.records["appleid.credentials.v1"] = Data("bad record".utf8)
failure(errSecDecode) { _ = try Keychain.readLogin(using: s.adapter) }
s.records["appleid.credentials.v1"] = try JSONEncoder().encode(Keychain.Login(email: "", password: "bad"))
failure(errSecDecode) { _ = try Keychain.readLogin(using: s.adapter) }
let imported = Storage()
try Keychain.importAll(["appleid.email": "importEmail", "appleid.password": "importPassword"], using: imported.adapter)
let importedLogin = try Keychain.readLogin(using: imported.adapter)
precondition(importedLogin == .init(email: "importEmail", password: "importPassword"))
precondition(imported.records.count == 1 && imported.records["appleid.credentials.v1"] != nil)
let beforeImport = imported.records
failure(errSecDecode) { try Keychain.importAll(["appleid.email": "half"], using: imported.adapter) }
failure(errSecDecode) { try Keychain.importAll(["appleid.credentials.v1": "bad", "appleid.email": "stale", "appleid.password": "stale"], using: imported.adapter) }
precondition(imported.records == beforeImport)
imported.updateStatus = -25308
failure(-25308) { try Keychain.importAll(["appleid.email": "next", "appleid.password": "next"], using: imported.adapter) }
precondition(imported.records == beforeImport)
let fresh = Storage()
fresh.addStatus = -34018
failure(-34018) { try Keychain.writeLogin(email: "new", password: "new", using: fresh.adapter) }
precondition(fresh.records.isEmpty)
fresh.addStatus = errSecSuccess; fresh.duplicateOnce = true
try Keychain.writeLogin(email: "finalEmail", password: "finalPassword", using: fresh.adapter)
let final = try Keychain.readLogin(using: fresh.adapter)
precondition(final == .init(email: "finalEmail", password: "finalPassword"))
// Many replacement commits never expose one field from another generation.
for n in 0..<250 {
    try Keychain.writeLogin(email: "email\(n)", password: "password\(n)", using: fresh.adapter)
    let login = try Keychain.readLogin(using: fresh.adapter)
    precondition(login == .init(email: "email\(n)", password: "password\(n)"))
}
DispatchQueue.concurrentPerform(iterations: 250) { n in
    do {
        try Keychain.writeLogin(email: "email\(n)", password: "password\(n)", using: fresh.adapter)
        guard let login = try Keychain.readLogin(using: fresh.adapter) else { preconditionFailure("missing committed pair") }
        precondition(login.password == login.email.replacingOccurrences(of: "email", with: "password"))
    } catch { preconditionFailure("unexpected concurrent storage failure") }
}
print("PASS production atomic login pair, legacy preservation, update/add failure, duplicate race, corrupt/locked fail-closed, 250 sequential and 250 concurrent commits")
'''
# Swift precondition's autoclosure cannot throw.
checks = checks.replace('precondition(try Keychain.readLogin(using: s.adapter) == nil)', 'do { let login = try Keychain.readLogin(using: s.adapter); precondition(login == nil) }')
with tempfile.TemporaryDirectory() as directory:
    p = pathlib.Path(directory)
    (p/'main.swift').write_text(context['shim'] + context['production'] + checks)
    subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5',str(p/'main.swift'),'-o',str(p/'test')], check=True)
    result = subprocess.run([str(p/'test')], check=True, capture_output=True, text=True)
    assert 'legacyEmail' not in result.stdout and 'newPassword' not in result.stdout
    print(result.stdout, end='')
store = (root/'ios-app/Apps/AppsStore.swift').read_text()
login = store.split('    func signIn(email:',1)[1].split('    func ensureSession()',1)[0]
assert 'try Keychain.writeLogin(email: email, password: password)' in login
assert 'Keychain.write("appleid.email"' not in store and 'Keychain.write("appleid.password"' not in store
restore = store.split('    func ensureSession()',1)[1].split('    func refreshAccount()',1)[0]
assert 'restoreForEnsureSession()' in restore
assert 'Keychain.readLogin' not in restore
assert 'SideloadService.login(' not in restore
assert 'exportDeveloperSession(activationLease:' in login
assert login.index('persistOwnDeveloperSession(') < login.index('try Keychain.writeLogin(email: email, password: password)')
handoff = store.split('nonisolated static func importHandoffIfNeeded()',1)[1].split('@Published var launchCandidate',1)[0]
assert handoff.index('catch { return }') < handoff.index('ud.set(true')
print('PASS all developer login/save/restore routes consume one committed record and failed handoff remains retryable')
