#!/usr/bin/env python3
"""Execute production selection and credential-write logic without UIKit.
The fake backend tests failure semantics, not Apple Keychain integration.
"""
import os
import pathlib
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
certificate = (ROOT / "ios-app/Apps/CertificateInstall.swift").read_text()
storage = (ROOT / "ios-app/Apps/SideloadService.swift").read_text()
route = certificate[certificate.index("    enum Route:"):certificate.index("    static func resolve()")]
start = storage.index("enum Keychain {")
write = storage[start:storage.index("    /// Every item", start)]
source = r'''
import Foundation
typealias OSStatus = Int32
typealias CFDictionary = [String: Any]
let kSecClass = "class", kSecClassGenericPassword = "generic"
let kSecAttrService = "service", kSecAttrAccount = "account"
let kSecValueData = "data", kSecAttrAccessible = "accessible"
let kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly = "after-unlock-device-only"
let errSecSuccess: Int32 = 0, errSecItemNotFound: Int32 = -25300
let errSecDuplicateItem: Int32 = -25299, errSecDecode: Int32 = -26275, errSecParam: Int32 = -50
let kSecReturnData = "returnData", kSecMatchLimit = "matchLimit", kSecMatchLimitOne = "one"
// Native renewal boundary is mocked; this harness tests foreground credential writes.
let kSecUseAuthenticationUI = "authenticationUI", kSecUseAuthenticationUIFail = "failWithoutUI"
var foregroundRequests = 0
func al_sl_renewal_is_noninteractive() -> Int32 { 0 }
func al_sl_renewal_require_foreground() { foregroundRequests += 1 }
func SecItemCopyMatching(_ q: CFDictionary, _ out: UnsafeMutablePointer<AnyObject?>) -> OSStatus { errSecItemNotFound }
var status: Int32 = 0
var stored = Data("old".utf8)
var updates = 0, additions = 0, deletions = 0
func SecItemUpdate(_ query: CFDictionary, _ changes: CFDictionary) -> Int32 {
    updates += 1
    precondition(query[kSecAttrService] as? String == "com.aircard.sideloader")
    precondition(changes[kSecAttrAccessible] == nil)
    if status == 0 { stored = changes[kSecValueData] as! Data }
    return status
}
func SecItemAdd(_ query: CFDictionary, _ unused: UnsafeMutableRawPointer?) -> Int32 {
    additions += 1
    stored = query[kSecValueData] as! Data
    return 0
}
func SecItemDelete(_ query: CFDictionary) -> Int32 {
    deletions += 1
    stored = Data()
    return 0
}
'''
source += "\n" + write + "}\n"
source += "\nenum CertificateInstall {\n" + route + "}\n"
source += r'''
precondition(CertificateInstall.route(usableIDs: ["a","b"], defaultID:"b") == .automatic("b"))
precondition(CertificateInstall.route(usableIDs: ["a"], defaultID:nil) == .automatic("a"))
precondition(CertificateInstall.route(usableIDs: ["a","b"], defaultID:nil) == .choose)
precondition(CertificateInstall.route(usableIDs: ["a","b"], defaultID:"stale") == .choose)
precondition(CertificateInstall.route(usableIDs: [], defaultID:"stale") == .unavailable)
precondition(CertificateInstall.route(usableIDs: ["a"], defaultID:"a", cancelled:true) == .unavailable)
Keychain.set("appleid.email", nil)
Keychain.set("appleid.password", "")
precondition(updates == 0 && additions == 0 && stored == Data("old".utf8))
status = -25308 // temporarily unavailable protected storage
Keychain.set("appleid.password", "new")
precondition(updates == 1 && additions == 0 && stored == Data("old".utf8))
status = -50 // failed update must not delete, insert, or replace
Keychain.set("appleid.password", "new")
precondition(updates == 2 && additions == 0 && stored == Data("old".utf8))
status = errSecSuccess
Keychain.set("appleid.password", "new")
precondition(updates == 3 && additions == 0 && stored == Data("new".utf8))
status = errSecItemNotFound
Keychain.set("kv.session", "restored")
precondition(updates == 4 && additions == 1 && stored == Data("restored".utf8))
precondition(deletions == 0 && foregroundRequests == 2)
print("production selection and credential failure semantics PASS")
'''
with tempfile.TemporaryDirectory() as directory:
    directory = pathlib.Path(directory)
    swift = directory / "main.swift"
    binary = directory / "test"
    swift.write_text(source)
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)

operation = (ROOT / "ios-app/Apps/PersonalSigningOperation.swift").read_text()
view = (ROOT / "ios-app/Apps/AppsView.swift").read_text()
assert "defer { importStore?.busy = nil }" in operation
assert operation.index("importStore?.busy =") < operation.index("Task {", operation.index("func start("))
assert "try control.checkpoint()" in operation[operation.index("CertificateInstall.resolve()"):]
assert "CertificateOTA.install(source: input, sourceIsArchive: true" in operation
assert "autoUpdatePendingImport: pendingImport" in operation
assert "ProjectInstallLogView(signing: certificateSigning" in view
assert "if certificateSigning.state?.projectID == current.id { showCertificateLog = true }" in view
assert "if let onSelect { onSelect(identity); return }" in certificate
assert storage.count("SecItemDelete(") == 1
store = (ROOT / "ios-app/Apps/AppsStore.swift").read_text()
assert store.count("Keychain.wipe()") == 1
assert "Keychain.wipe()" in store[store.index("func signOut("):]
print("production import lifecycle source contracts PASS")
