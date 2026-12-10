#!/usr/bin/env python3
"""Execute the production Keychain wrapper against an isolated native-operation adapter."""
import os, pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[1]
text = (root/'ios-app/Apps/SideloadService.swift').read_text()
production = text[text.index('enum Keychain {'):text.index('// MARK: - Prompts')]
shim = '''
import Foundation
#if canImport(Security)
import Security
#else
// Linux-only native boundary declarations. The unchanged production logic uses injected operations.
typealias OSStatus = Int32
typealias CFDictionary = [String: Any]
let errSecSuccess: OSStatus = 0, errSecItemNotFound: OSStatus = -25300
let errSecDuplicateItem: OSStatus = -25299, errSecDecode: OSStatus = -26275, errSecParam: OSStatus = -50
let kSecClass = "class", kSecClassGenericPassword = "generic", kSecAttrService = "service"
let kSecAttrAccount = "account", kSecReturnData = "returnData", kSecMatchLimit = "limit"
let kSecMatchLimitOne = "one", kSecMatchLimitAll = "all", kSecValueData = "data"
let kSecAttrAccessible = "accessible", kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly = "afterFirstUnlock"
let kSecReturnAttributes = "attributes"
let kSecUseAuthenticationUI = "authenticationUI", kSecUseAuthenticationUIFail = "failWithoutUI"
func SecItemCopyMatching(_ q: CFDictionary, _ out: UnsafeMutablePointer<AnyObject?>) -> OSStatus { fatalError("real storage forbidden") }
func SecItemUpdate(_ q: CFDictionary, _ changes: CFDictionary) -> OSStatus { fatalError("real storage forbidden") }
func SecItemAdd(_ q: CFDictionary, _ out: UnsafeMutablePointer<AnyObject?>?) -> OSStatus { fatalError("real storage forbidden") }
func SecItemDelete(_ q: CFDictionary) -> OSStatus { fatalError("real storage forbidden") }
#endif
// Native scope is mocked. These tests execute only injected Keychain operations.
var noninteractiveRenewal: Int32 = 0
func al_sl_renewal_is_noninteractive() -> Int32 { noninteractiveRenewal }
func al_sl_renewal_require_foreground() {}
'''
checks = r'''
final class Fixture {
    var data: AnyObject? = Data("SECRET_VALUE".utf8) as NSData
    var readStatus: OSStatus = errSecSuccess
    var updateStatuses: [OSStatus] = [errSecSuccess]
    var addStatus: OSStatus = errSecSuccess
    var updates = 0, adds = 0, reads = 0
    var expectedCategory = "appleid.password"
    var expectsNoUI = false
    func query(_ raw: CFDictionary) {
        let q = raw as! [String: Any]
        precondition(q[kSecAttrService as String] as? String == "com.aircard.sideloader")
        precondition(q[kSecAttrAccount as String] as? String == expectedCategory)
        precondition(q["accessGroup"] == nil)
        if expectsNoUI {
            precondition(q[kSecUseAuthenticationUI as String] as? String == kSecUseAuthenticationUIFail as String)
        } else { precondition(q[kSecUseAuthenticationUI as String] == nil) }
    }
    var adapter: Keychain.SecurityOperations {
        .init(copy: { raw, output in
            self.query(raw); self.reads += 1; output.pointee = self.data; return self.readStatus
        }, update: { raw, changes in
            self.query(raw); self.updates += 1
            let attributes = changes as! [String: Any]
            precondition(attributes.count == 1 && attributes[kSecValueData as String] is Data)
            return self.updateStatuses.removeFirst()
        }, add: { raw in
            self.query(raw); self.adds += 1
            let attributes = raw as! [String: Any]
            precondition(attributes[kSecAttrAccessible as String] != nil)
            return self.addStatus
        })
    }
}
func expectFailure(_ status: OSStatus, _ body: () throws -> Void) {
    do { try body(); preconditionFailure("expected storage failure") }
    catch let error as Keychain.Failure { precondition(error.status == status && !error.localizedDescription.contains("SECRET")) }
    catch { preconditionFailure("wrong error type") }
}
let f = Fixture()
let value = try Keychain.read("appleid.password", using: f.adapter)
precondition(value == "SECRET_VALUE" && f.reads == 1)
f.readStatus = errSecItemNotFound
let missing = try Keychain.read("appleid.password", using: f.adapter)
precondition(missing == nil)
for code: OSStatus in [-25308, -34018] {
    f.readStatus = code
    expectFailure(code) { _ = try Keychain.read("appleid.password", using: f.adapter) }
}
f.readStatus = errSecSuccess; f.data = Data([0xff]) as NSData
expectFailure(errSecDecode) { _ = try Keychain.read("appleid.password", using: f.adapter) }
f.data = NSNumber(value: 3)
expectFailure(errSecDecode) { _ = try Keychain.read("appleid.password", using: f.adapter) }
try Keychain.write("appleid.password", "new", using: f.adapter)
precondition(f.updates == 1 && f.adds == 0)
let u = f.updates
try Keychain.write("appleid.password", nil, using: f.adapter)
try Keychain.write("appleid.password", "", using: f.adapter)
precondition(f.updates == u && f.adds == 0)
f.updateStatuses = [errSecItemNotFound]
try Keychain.write("appleid.password", "new", using: f.adapter)
precondition(f.adds == 1)
f.updateStatuses = [-25308]
expectFailure(-25308) { try Keychain.write("appleid.password", "new", using: f.adapter) }
precondition(f.adds == 1)
f.updateStatuses = [errSecItemNotFound]; f.addStatus = -34018
expectFailure(-34018) { try Keychain.write("appleid.password", "new", using: f.adapter) }
f.updateStatuses = [errSecItemNotFound, errSecSuccess]; f.addStatus = errSecDuplicateItem
try Keychain.write("appleid.password", "new", using: f.adapter)
f.updateStatuses = [errSecItemNotFound, -25308]
expectFailure(-25308) { try Keychain.write("appleid.password", "new", using: f.adapter) }
precondition(f.updateStatuses.isEmpty)
f.expectedCategory = "kv.SECRET_DYNAMIC_KEY"; f.readStatus = -34018
expectFailure(-34018) { _ = try Keychain.read(f.expectedCategory, using: f.adapter) }
// Explicit Swift credential reads and native scoped signing reads/writes must all fail without UI.
let bg = Fixture()
bg.expectsNoUI = true
_ = try Keychain.read("appleid.password", noninteractive: true, using: bg.adapter)
noninteractiveRenewal = 1
_ = try Keychain.read("appleid.password", using: bg.adapter)
try Keychain.write("appleid.password", "background", using: bg.adapter)
bg.updateStatuses = [errSecItemNotFound]
try Keychain.write("appleid.password", "background", using: bg.adapter)
precondition(bg.adds == 1)
bg.updateStatuses = [-25308]
expectFailure(-25308) { try Keychain.write("appleid.password", "background", using: bg.adapter) }
precondition(bg.adds == 1)
noninteractiveRenewal = 0
bg.expectsNoUI = false
_ = try Keychain.read("appleid.password", using: bg.adapter)
print("PASS scoped and explicit no-UI Keychain reads, scoped update/add, locked-update preservation and policy isolation")
print("PASS production developer Keychain read/update/add preservation, exact status, duplicate race and attribute stability")
'''
with tempfile.TemporaryDirectory() as directory:
    source = pathlib.Path(directory)/'main.swift'; binary = pathlib.Path(directory)/'keychain'
    source.write_text(shim + production + checks)
    subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5',str(source),'-o',str(binary)],check=True)
    result = subprocess.run([str(binary)],capture_output=True,text=True,check=True)
    assert 'SECRET' not in result.stdout and 'SECRET' not in result.stderr
    print(result.stdout,end='')
store = (root/'ios-app/Apps/AppsStore.swift').read_text()
restore = store.split('    func ensureSession(',1)[1].split('    func refreshAccount()',1)[0]
assert 'try Keychain.readLogin(noninteractive: renewal?.noninteractive == true)' in restore
assert 'Keychain.wipe' not in restore and 'Keychain.set' not in restore
login = store.split('    func signIn(email:',1)[1].split('    func ensureSession(',1)[0]
assert 'try Keychain.writeLogin(email: email, password: password)' in login
assert 'Keychain.write("appleid.email"' not in login and 'Keychain.write("appleid.password"' not in login
refresh = (root/'ios-app/Apps/MirsaNativeRefresh.swift').read_text()
assert 'static let isReady = false' in refresh
assert refresh.index('guard Self.isReady else') < refresh.index('MirsaSelfRenewReceipt.recordPending')
print('PASS checked developer credential restore and isolated self-renew regression rollback')
