import os, pathlib, subprocess, tempfile, unittest
ROOT=pathlib.Path(__file__).resolve().parents[2]
MOCK=r"""
import Foundation
typealias OSStatus = Int32
typealias CFDictionary = NSDictionary
typealias CFTypeRef = AnyObject
let errSecSuccess: Int32 = 0
let errSecItemNotFound: Int32 = -25300
let kSecClass="class", kSecClassGenericPassword="generic", kSecAttrService="service", kSecAttrAccount="account"
let kSecAttrSynchronizable="sync", kSecUseAuthenticationUI="ui", kSecUseAuthenticationUIFail="fail"
let kSecReturnAttributes="attrs", kSecReturnData="data", kSecMatchLimit="limit", kSecMatchLimitOne="one"
let kSecAttrAccessible="accessible", kSecValueData="value", kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly="after-first-device"
@MainActor final class UIApplication {
    static let shared=UIApplication()
    enum State { case active, background }
    var isProtectedDataAvailable=true
    var applicationState=State.active
}
var item: [String:Any]? = nil
var failUpdate=false
var corruptRead=false
func SecItemCopyMatching(_ query: CFDictionary, _ result: inout CFTypeRef?) -> OSStatus {
    guard var value=item else { return errSecItemNotFound }
    if corruptRead { value[kSecAttrAccessible]="wrong" }
    result=value as NSDictionary
    return 0
}
func SecItemAdd(_ query: CFDictionary, _ ignored: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    if item != nil { return -25299 }
    item=query as? [String:Any]
    return 0
}
func SecItemUpdate(_ query: CFDictionary, _ update: CFDictionary) -> OSStatus {
    if failUpdate { return -50 }
    guard item != nil else { return errSecItemNotFound }
    item![kSecValueData]=update[kSecValueData]
    return 0
}
"""
MAIN=r"""
extension MirsaNativeHandoffStateStore {
    static func testInstance() -> MirsaNativeHandoffStateStore { .init() }
}
@main struct Test {
 @MainActor static func main() throws {
  typealias Store=MirsaNativeHandoffStateStore
  var count=0
  func check(_ v: Bool) { count += 1; precondition(v) }
  func rejects(_ f: () throws -> Void) {
    do { try f(); preconditionFailure("accepted") } catch { count += 1 }
  }
  let store=Store.testInstance()
  rejects { _=try store.snapshot() }
  try store.openAfterRestart()
  check(item![kSecAttrAccessible] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
  var state=try store.snapshot()
  check(state.revision == 0)
  var next=state
  next.revision=1
  next.pending=Data([1])
  next.active=Data([2,3])
  next.enrollment=Data([4])
  next.consumed=[Data(repeating: 1,count: 32)]
  try store.replace(expected: state,with: next)
  check(try store.snapshot() == next)
  let restart=Store.testInstance()
  try restart.openAfterRestart()
  state=try restart.snapshot()
  check(state.pending == nil && state.active == next.active && state.enrollment == next.enrollment)
  check(state.revision == 2 && state.consumed == next.consumed)
  var invalid=state
  invalid.consumed.append(invalid.consumed[0])
  rejects { try invalid.validate() }
  invalid=state; invalid.consumed=[Data([1])]
  rejects { try invalid.validate() }
  invalid=state; invalid.schema=3
  rejects { try invalid.validate() }
  invalid=state; invalid.pending=Data(repeating:0,count:262145)
  rejects { try invalid.validate() }
  invalid=state; invalid.active=Data(repeating:0,count:262145)
  rejects { try invalid.validate() }
  invalid=state; invalid.enrollment=Data(repeating:0,count:131073)
  rejects { try invalid.validate() }
  var preserved=item![kSecValueData] as! Data
  invalid=state; invalid.revision=3; invalid.consumed=[]
  rejects { try restart.replace(expected:state,with:invalid) }
  check(item![kSecValueData] as! Data == preserved)
  rejects { _=try restart.snapshot() } // poisoned
  let active=Store.testInstance()
  try active.openAfterRestart()
  state=try active.snapshot(); next=state; next.revision += 1
  preserved=item![kSecValueData] as! Data
  failUpdate=true
  rejects { try active.replace(expected:state,with:next) }
  check(item![kSecValueData] as! Data == preserved)
  failUpdate=false
  let corrupt=Store.testInstance()
  corruptRead=true
  rejects { try corrupt.openAfterRestart() }
  corruptRead=false
  rejects { try corrupt.openAfterRestart() }
  let background=Store.testInstance()
  UIApplication.shared.applicationState = .background
  rejects { try background.openAfterRestart() }
  UIApplication.shared.applicationState = .active
  rejects { try background.openAfterRestart() }
  let locked=Store.testInstance()
  UIApplication.shared.isProtectedDataAvailable=false
  rejects { try locked.openAfterRestart() }
  UIApplication.shared.isProtectedDataAvailable=true
  let mismatch=Store.testInstance()
  try mismatch.openAfterRestart()
  state=try mismatch.snapshot(); next=state; next.revision += 1
  var stale=state; stale.revision=0
  rejects { try mismatch.replace(expected:stale,with:next) }
  check(try PropertyListDecoder().decode(Store.Record.self, from:item![kSecValueData] as! Data) == state)
  print("PASS \(count) production storage logic checks with mocked platform APIs, not Keychain evidence")
 }
}
"""
class Storage(unittest.TestCase):
 def test_actual_adapter_with_mock_platform(self):
  source=(ROOT/"ios-app/Apps/MirsaNativeHandoffStateStore.swift").read_text()
  self.assertNotIn("kSecAttrAccessibleWhenUnlocked",source)
  self.assertNotIn("SecItemDelete",source)
  source="\n".join(x for x in source.splitlines() if not x.startswith("import "))
  with tempfile.TemporaryDirectory() as td:
   p=pathlib.Path(td)
   (p/"Storage.swift").write_text(MOCK+"\n"+source+"\n"+MAIN)
   subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5","-parse-as-library",str(p/"Storage.swift"),"-o",str(p/"test")],check=True)
   subprocess.run([str(p/"test")],check=True)
if __name__=="__main__": unittest.main()
