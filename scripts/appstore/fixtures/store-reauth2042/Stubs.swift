import Foundation
import ApplePackage
struct MirsaStoreApp { var platform:EntityType = .iPhone; var requestedCountry:String? = nil; var id: Int64 = 1; var bundleID = "test.app"; var software: Software { Software() }; init() {}; init(id:Int64,bundleID:String,name:String,version:String,price:Double?,artworkURL:String,requestedCountry:String? = nil, platform:EntityType = .iPhone) {self.platform=platform;self.id=id;self.bundleID=bundleID;self.requestedCountry=requestedCountry}; init(_ s: Software,requestedCountry:String? = nil) { id=s.id;bundleID=s.bundleID;self.requestedCountry=requestedCountry } }
struct MirsaStoreAccount: Equatable { let email: String;let country:String;let name:String }
enum MirsaStoreLogin: Equatable { case signedIn(MirsaStoreAccount), verificationRequired }
enum MirsaStoreError: Error, Equatable { case macDownloadUnsupported, busy, signedOut, invalidInput, invalidPackage, untrustedURL, serviceUnavailable, operationCancelled, invalidVerificationCode, verificationPasswordChanged, duplicateVerificationCode, verificationRequired, licenseRequired, freeAppsOnly, keychain(Int32) }
enum MirsaStoreSessionError: Error { case verificationRequired, sessionExpired }
enum MirsaStoreReauthentication { static var report: (() -> Void)? }
struct MirsaStorePurchaseAuthorization: Error {}
struct MirsaStoreAuthDiagnostic: Error { var appleCode:String?; init(_ e: AuthenticationServiceError) {} }
protocol MirsaStoreVault { func read(_ key:String)throws->Data?;func write(_ data:Data,key:String)throws;func remove(_ key:String)throws }
final class MirsaStoreKeychain: MirsaStoreVault {
 var data:[String:Data]=[:]; var failRead=false
 func read(_ key:String)throws->Data? { if failRead { throw MirsaStoreError.keychain(-25308) };return data[key] }
 func write(_ value:Data,key:String)throws { data[key]=value }
 func remove(_ key:String)throws { data[key]=nil }
}
protocol MirsaStoreAuthentication { func authenticate(email:String,password:String,code:String)async throws->Account }
protocol MirsaStoreEngine {
 func catalogContains(app:Software,country:String)async throws->Bool?
 func configure(guid:String)
 func authentication()async throws->any MirsaStoreAuthentication
 func search(term:String,country:String,limit:Int)async throws->[Software]
 func lookup(bundleID:String,country:String)async throws->Software
 func acquire(account:inout Account,app:Software)async throws
 func manifest(account:inout Account,app:Software,version:String?)async throws->DownloadOutput
 func versions(account:inout Account,app:Software)async throws->[String]
 func versionMetadata(account:inout Account,app:Software,version:String)async throws->String
}
protocol MirsaStorePackages { func fetch(output:DownloadOutput,bundleID:String)async throws->URL;func cancel() }
struct AppleStorePackages: MirsaStorePackages {
 func fetch(output:DownloadOutput,bundleID:String)async throws->URL { URL(fileURLWithPath:"/tmp/offline.ipa") }
 func cancel() {}
}
enum StoreResumeStore { static func clearAll() {} }
enum MirsaManagedTmp { static func end(_ u:URL) {} }
@propertyWrapper struct Local<Value> { var wrappedValue: Value; var projectedValue: TaskLocal<Value> { TaskLocal(wrappedValue: wrappedValue) } }
enum StoreResumeContext { @Local static var account = "" }
enum MirsaStoreServerClient {
 struct VersionMetadata: Sendable { let externalVersionID:String;let status:String;let version:String? }
 static func numericVersion(_ s:String)->Bool { UInt64(s) != nil }
}
struct MirsaStorePurchase {}
struct PurchaseHistoryDiagnostic:Error { enum Stage { case setup };let stage:Stage;let detail:String }
enum MirsaStorePurchaseHistory { static func fetch(owner:Account,guid:String)async throws->[MirsaStorePurchase] { [] } }
actor MirsaStoreGUIDLease {
 static let shared = MirsaStoreGUIDLease()
 func run<T>(guid:String,operation:()async throws->T)async throws->T { try await operation() }
}
enum MirsaStoreCode { static func valid(_ s:String)->String? { s.count == 6 ? s : nil } }
enum MirsaStorePolicy {
 static func country(_ s:String)throws->String { s.uppercased() }
 static func version(_ s:String?)throws->String? { s }
 static func requireFree(_ p:Double?)throws { if p != 0 { throw MirsaStoreError.freeAppsOnly } }
 static func downloadURL(_ u:URL)throws {}
}
final class ApplePackageStoreEngine: MirsaStoreEngine, MirsaStoreAuthentication {
 var guid = ""; var calls = 0; var authCalls = 0;var acquisitions = 0;var failures:[Error] = []
 var authFailure:Error?;var identity = "123"; var acquireFailures: [Error] = []
 func configure(guid:String) { self.guid=guid }
 func authentication()async throws->any MirsaStoreAuthentication { authCalls += 1; return self }
 func authenticate(email:String,password:String,code:String)async throws->Account {
  if let authFailure, code.isEmpty { throw authFailure }
  var a=Account();a.email=email;a.directoryServicesIdentifier=identity;return a
 }
 func search(term:String,country:String,limit:Int)async throws->[Software] { [] }
 func lookup(bundleID:String,country:String)async throws->Software { Software() }
 func acquire(account:inout Account,app:Software)async throws { acquisitions += 1; if !acquireFailures.isEmpty { throw acquireFailures.removeFirst() } }
 func manifest(account:inout Account,app:Software,version:String?)async throws->DownloadOutput {
  calls += 1
  if !failures.isEmpty { throw failures.removeFirst() }
  var metadata:[String:Any]=["softwareVersionBundleId":app.bundleID,"itemId":app.id]
  if let version { metadata["softwareVersionExternalIdentifier"]=version }
  return DownloadOutput(downloadURL:"https://test.apple.com/app",sinfs:[.init(sinf:Data([1]))],iTunesMetadata:try PropertyListSerialization.data(fromPropertyList:metadata,format:.xml,options:0))
 }
 func versions(account:inout Account,app:Software)async throws->[String] { [] }
 func versionMetadata(account:inout Account,app:Software,version:String)async throws->String { "1" }
}

extension MirsaStoreAuthentication { func authenticate(email:String,password:String,code:String,existingAccount:Account?)async throws->Account { try await authenticate(email:email,password:password,code:code) } }

enum MirsaStoreGateState { case authorized,denied,unknown }
enum MirsaStoreServerError:Error { case code(String); init(code:String) {self = .code(code)} }
enum StoreSearchQuery { case name(String),appID(String); static func parse(_ s:String)throws->Self {.name(s)} }
extension MirsaStoreEngine { func catalogContains(app:Software,country:String)async throws->Bool? { nil };func versionMetadata(account:inout Account,app:Software,version:String)async throws->String { "1" } }

enum MirsaStoreCommerceError: Error { case termsRequired, accountSetupRequired, subscriptionRequired, temporarilyUnavailable, accountRegionMismatch, appUnavailableInAccountRegion; static func availability(accountCountry:String,requestedCountry:String?,catalogPresent:Bool?) -> Self { .temporarilyUnavailable } }

extension MirsaStoreEngine {
 func search(term:String,country:String,limit:Int,platform:EntityType)async throws->[Software] { try await search(term:term,country:country,limit:limit) }
 func lookup(bundleID:String,country:String,platform:EntityType)async throws->Software { try await lookup(bundleID:bundleID,country:country) }
}

enum StoreCatalogPresence { static func decode(_ data:Data,requested:Set<Int64>)throws->Set<Int64> { throw MirsaStoreError.serviceUnavailable } }
