#!/usr/bin/env python3
"""Compile complete production installSelf and network gate against boundary doubles.
Exercises entry, real file-copy/metadata, intent, bridge result and failure handling.
No Apple credentials, authenticated device, signature acceptance or upload proof.
"""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
store = (root / "ios-app/Apps/AppsStore.swift").read_text()
gate = store[store.index("    func realAppNetworkReady("):store.index("\n    static func busyMessage()")]
entry = store[store.index("    func installSelf("):store.index("\n    /// Turn the raw connection error")]
policy = (root / "ios-app/Apps/WiFiPathMonitor.swift").read_text().split("@MainActor", 1)[0].replace("import Network", "")
shim = r"""
func tr(_ en:String,_ ar:String)->String {en}
func tr5(_ en:String,_ ar:String,de:String,ckb:String,kmr:String)->String {en}
func personalText(_ en:String,_ ar:String)->String {en}
enum SideloadError: Error {case message(String)}
enum L {static func t(_ s:String)->String {s};static func f(_ s:String,_ a:String)->String {s}}
struct Bundle {
 static let main=Bundle()
 static var fixture=URL(fileURLWithPath:"/unused")
 var bundleURL:URL {Self.fixture}
 var bundleIdentifier:String? {"com.alaa.mirsa.SYNTHETIC"}
 func object(forInfoDictionaryKey key:String)->Any? {key == "CFBundleVersion" ? "8.544.66" : nil}
}
final class AppViewModel {}
enum Phase {case signing,installing}
@MainActor final class InstallTracker {
 static let shared=InstallTracker()
 func begin(key:String,phase:Phase)->Int {1}
 func end(_ token:Int) {}
}
enum MirsaInstallMode {static var ownCertificate=false}
enum UpdaterMetadata {
 static var accepts=true
 static func acceptsUpdate(remoteBuild:String?,installedBuild:String,remoteVersion:String?,installedVersion:String)->Bool {accepts}
}
enum MirsaUpdater {static let currentBuild="8.544.66";static let currentVersion="2.9.14"}
enum CertificateOTA {
 static var calls=0
 static func install(source:URL) async throws {calls += 1}
}
@MainActor final class MirsaInstallActivity {
 static let shared=MirsaInstallActivity()
 func setPhase(_ phase:Phase,title:String?=nil) {}
 func finish(success:Bool) {}
 func updateProgress(_ fraction:Double) {}
}
@MainActor final class MirsaOperationProgress {
 static let shared=MirsaOperationProgress()
 func begin(appID:String,phase:Phase)->Int {1}
 func finish(_ token:Int) {}
 func update(_ token:Int,phase:Phase,fraction:Double?) {}
}
@MainActor final class MirsaCompletionFeedback {
 enum Outcome {case success,failure}
 static let shared=MirsaCompletionFeedback()
 static func outcome(for error:Error)->Outcome {.failure}
 func finish(operationID:Int,outcome:Outcome) {}
}
struct VPNRetrySource {let app:URL;init(source:URL) throws {app=source}}
enum Owned {
 static var root=URL(fileURLWithPath:"/unused")
 static var path:UnsafeMutablePointer<CChar>?
 static var count=0
}
func MirsaInstallOwnedCreate(_ owner:UnsafePointer<CChar>)->OpaquePointer? {
 Owned.count += 1
 let workspace=Owned.root.appendingPathComponent("owned-\(Owned.count)")
 try! FileManager.default.createDirectory(at:workspace,withIntermediateDirectories:true)
 Owned.path=strdup(workspace.path)
 return OpaquePointer(bitPattern:1)
}
func MirsaInstallOwnedLastError()->UnsafePointer<CChar>? {nil}
func MirsaInstallOwnedFinish(_ owner:OpaquePointer)->Int32 {0}
func MirsaInstallOwnedPath(_ owner:OpaquePointer)->UnsafePointer<CChar>? {Owned.path.map { UnsafePointer<CChar>($0) }}
enum SelfInstallIdentity44 {
 static var calls=0
 static func prepare(copy:URL,running:URL,runningID:String?,setup:Bool,team:String?) throws {calls += 1}
}
enum LocalDevVPNRoute {static func mainURLTypes(_ current:[[String:Any]])->[[String:Any]] {current}}
enum Keychain {static func exportAll()->[String:String] {[:]}}
enum PairingController {static func pairingFilePath()->String {"/missing-fixture-pairing"}}
enum MirsaSelfRenewReceipt {static func clearPending() {}}
enum SideloadService {
 static var intents:[String]=[]
 static var fail=false
 static func install(appPath:String,explicitIntent:String,progress:(Double,String)->Void) throws -> [String:Any] {
  precondition(FileManager.default.fileExists(atPath:appPath+"/Info.plist"))
  intents.append(explicitIntent)
  if fail {throw SideloadError.message("fixture signing rejected")}
  return ["profile_only":explicitIntent == "selfRenew54" || explicitIntent == "selfRenew60",
          "install_accepted":true,"bundle_id":Bundle.main.bundleIdentifier!,
          "expires":Date().timeIntervalSince1970+86400]
 }
}
@MainActor final class WiFiPathMonitor {
 static let shared=WiFiPathMonitor()
 var state:WiFiPathState = .notWifi
 var resolves=0
 func resolve() async->WiFiPathState {resolves += 1;return state}
}
struct Account {let teamID="SYNTHETIC"}
struct Pending {let replacingContainerID:String?=nil}
@MainActor final class AppsStore {
 static let shared=AppsStore()
 static var isSetupMode=false
 static let handoffName="fixture-handoff.json",handoffPairingName="fixture-pairing"
 var error:String?,busy:String?,toast:String?
 var selfRenewAccepted=false,selfRenewProfileOnly=false
 var pendingInstallInProgress=false,needsRepair=true
 var containerReplacementInFlight:String?,pending:Pending?
 var deletingApps:[String]=[]
 var account:Account?=Account()
 var ownExpiry:Date?,installedSelfBundleID:String?
 var progress:Double=0
 var vpnRetry:(() async->Void)?
 var errorOffersLocalDevVPN=false,errorOffersSettings=false
 var route=true,pairing=true,authenticated=true,quarantineAllowed=true,operationsAllowed=true
 var sessionCalls=0
 func containerOperationsAllowed()->Bool {operationsAllowed}
 func networkReady(_ vm:AppViewModel?)->Bool {route && pairing}
 func ensureSession() async->Bool {sessionCalls += 1;return authenticated}
 func igQuarantineOperationsAllowed55()->Bool {quarantineAllowed}
 static func busyMessage()->String {"busy"}
 static func withNextStep(_ s:String)->String {s}
 static func friendly(_ error:Error)->String {"fixture rejected"}
 func fail(_ message:String,offersSettings:Bool) {error=message;errorOffersSettings=offersSettings}
"""
checks = r"""
}
@main struct Runner {
 @MainActor static func main() async throws {
  let fm=FileManager.default
  let root=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at:root,withIntermediateDirectories:true)
  defer {try? fm.removeItem(at:root)}
  Bundle.fixture=root.appendingPathComponent("running.app")
  Owned.root=root
  try fm.createDirectory(at:Bundle.fixture,withIntermediateDirectories:true)
  let info:[String:Any]=["CFBundleIdentifier":Bundle.main.bundleIdentifier!,
    "CFBundleVersion":"8.544.66","CFBundleShortVersionString":"2.9.14"]
  try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0).write(to:Bundle.fixture.appendingPathComponent("Info.plist"))
  let receipt="mirsa.selfRenew.profileReceipt"
  let defaults=UserDefaults.standard
  let previous=defaults.object(forKey:receipt)
  defer {if let previous {defaults.set(previous,forKey:receipt)} else {defaults.removeObject(forKey:receipt)}}
  let vm=AppViewModel(),monitor=WiFiPathMonitor.shared
  var cases=0
  for accepted in [false,true] {
   for path in [WiFiPathState.notWifi,.unknown,.wifi] {
    let s=AppsStore()
    SideloadService.intents=[];monitor.resolves=0;monitor.state=path
    await s.installSelf(vm:vm,returnWhenAccepted:accepted)
    precondition(s.selfRenewAccepted && s.selfRenewProfileOnly && !s.needsRepair && s.error == nil)
    precondition(s.sessionCalls == 1 && monitor.resolves == 0)
    precondition(SideloadService.intents == [accepted ? "selfRenew60":"selfRenew54"])
    precondition(s.installedSelfBundleID == Bundle.main.bundleIdentifier && s.ownExpiry != nil)
    cases += 1
   }
  }
  for source in [nil,Bundle.fixture] as [URL?] {
   StoreSetup: for setup in [false,true] {
    if source == nil && !setup {continue StoreSetup}
    AppsStore.isSetupMode=setup
    for path in [WiFiPathState.notWifi,.unknown,.wifi] {
     let s=AppsStore()
     SideloadService.intents=[];monitor.resolves=0;monitor.state=path
     await s.installSelf(vm:vm,from:source)
     precondition(monitor.resolves == 1 && !s.selfRenewProfileOnly)
     if path == .wifi {
      precondition(s.error == nil && SideloadService.intents == [setup ? "setupInstall45":"updateInstall"])
     } else {
      precondition(SideloadService.intents.isEmpty && !s.selfRenewAccepted && s.sessionCalls == 0)
     }
     cases += 1
    }
   }
  }
  AppsStore.isSetupMode=false;monitor.state = .notWifi
  for failure in ["route","pairing","session","quarantine","operation","signing"] {
   let s=AppsStore()
   s.route=failure != "route";s.pairing=failure != "pairing";s.authenticated=failure != "session"
   s.quarantineAllowed=failure != "quarantine";s.operationsAllowed=failure != "operation"
   SideloadService.fail=failure == "signing";SideloadService.intents=[]
   await s.installSelf(vm:vm)
   precondition(!s.selfRenewAccepted && !s.selfRenewProfileOnly && s.needsRepair)
   precondition(SideloadService.intents.count == (failure == "signing" ? 1:0))
   if failure == "route" || failure == "pairing" {
    precondition(s.sessionCalls == 0 && s.vpnRetry != nil && s.errorOffersLocalDevVPN)
   }
   cases += 1
  }
  SideloadService.fail=false
  // The retained retry really re-enters installSelf after pairing becomes ready.
  let retry=AppsStore();retry.pairing=false;SideloadService.intents=[]
  await retry.installSelf(vm:vm)
  precondition(retry.vpnRetry != nil && !retry.selfRenewAccepted)
  retry.pairing=true
  let callback=retry.vpnRetry!
  await callback()
  precondition(retry.selfRenewProfileOnly && SideloadService.intents == ["selfRenew54"])
  cases += 1
  // OTA remains outside both the Apple ID tunnel path and the Wi-Fi gate.
  MirsaInstallMode.ownCertificate=true
  let ota=AppsStore();ota.route=false;ota.pairing=false
  monitor.resolves=0;SideloadService.intents=[]
  await ota.installSelf(vm:vm)
  precondition(CertificateOTA.calls == 1 && monitor.resolves == 0 && SideloadService.intents.isEmpty)
  cases += 1
  print("PASS complete production installSelf, network gate, file copy, intent/result and retry path, \(cases) cases; no device proof")
 }
}
"""
with tempfile.TemporaryDirectory(prefix="mirsa66-entry-") as tmp:
    p = Path(tmp)
    (p / "main.swift").write_text(policy + shim + gate + entry + checks)
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-parse-as-library",
                    str(p / "main.swift"), "-o", str(p / "test")], check=True)
    subprocess.run([str(p / "test")], check=True)
