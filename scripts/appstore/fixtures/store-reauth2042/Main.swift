import Foundation
import ApplePackage
func expect(_ ok: @autoclosure () -> Bool, _ message:String) { precondition(ok(),message) }
func setup() -> (MirsaStoreClient, MirsaStoreKeychain, ApplePackageStoreEngine) {
 let v=MirsaStoreKeychain(), e=ApplePackageStoreEngine()
 let d=UserDefaults(suiteName:UUID().uuidString)!
 return (MirsaStoreClient(vault:v,engine:e,defaults:d,pause:{ _ in }),v,e)
}
func login(_ c:MirsaStoreClient) async throws { _ = try await c.signIn(email:"owner@example.test",password:"secret") }
func expired(_ action:()async throws->URL)async throws {
 do { _ = try await action(); preconditionFailure("expected session expiry") }
 catch MirsaStoreSessionError.sessionExpired {}
}
@main struct Main {
 static func main()async throws {
  var count=0
  do {
   let (c,v,e)=setup(); try await login(c)
   let saved=try JSONDecoder().decode(Account.self,from:v.read("account")!)
   expect(saved.password.isEmpty,"account must not contain password")
   expect(try! v.read("reauth") != nil,"separate credential missing")
   e.failures=[StoreProductDiagnostic(expired:true)]
   _=try await c.downloadOwnedApp(MirsaStoreApp())
   expect(e.authCalls == 2 && e.calls == 2,"one refresh and retry")
   expect(e.acquisitions == 0,"owned download cannot buy")
   count += 1
  }
  do {
   let (c,v,e)=setup();try await login(c)
   let guid=e.guid; e.failures=[StoreProductDiagnostic(expired:true),StoreProductDiagnostic(expired:true)]
   try await expired { try await c.downloadOwnedApp(MirsaStoreApp()) }
   expect(e.authCalls == 2 && e.calls == 2,"refresh bounded")
   expect(try! v.read("account") == nil,"expired account removed")
   expect(try! v.read("reauth") == nil,"expired credential removed")
   expect(String(data:try! v.read("machine")!,encoding:.utf8) == guid,"GUID survives")
   count += 1
  }
  do {
   let (c,v,e)=setup();try await login(c); try v.remove("reauth")
   e.failures=[StoreProductDiagnostic(expired:true)]
   try await expired { try await c.downloadOwnedApp(MirsaStoreApp()) }
   expect(e.authCalls == 1,"no credential means no background login")
   count += 1
  }
  do {
   let (c,_,e)=setup();try await login(c)
   e.failures=[StoreProductDiagnostic(immediate:true)]
   try await expired { try await c.downloadOwnedApp(MirsaStoreApp()) }
   expect(e.authCalls == 1,"immediate expiry cannot refresh")
   count += 1
  }
  do {
   let (c,_,e)=setup();try await login(c)
   e.failures=[StoreProductDiagnostic(expired:true)];e.authFailure=AuthenticationError.verificationCodeRequired
   do { _=try await c.downloadOwnedApp(MirsaStoreApp());preconditionFailure("2FA required") }
   catch MirsaStoreSessionError.verificationRequired {}
   _=try await c.verify(code:"123456")
   expect(e.authCalls == 2,"2FA must reuse auth session")
   let account=try await c.currentAccount();expect(account != nil,"2FA restored account")
   count += 1
  }
  do {
   let (c,_,e)=setup();try await login(c);e.identity="999"
   e.failures=[StoreProductDiagnostic(expired:true)]
   try await expired { try await c.downloadOwnedApp(MirsaStoreApp()) }
   expect(e.calls == 1,"different DSID must not retry manifest")
   count += 1
  }
  do {
   let (c,_,e)=setup();try await login(c)
   e.failures=Array(repeating:StoreProductDiagnostic(license:true),count:3)
   _=try await c.acquireFreeAppAndDownload(MirsaStoreApp())
   expect(e.calls == 4 && e.acquisitions == 1,"one buy and three propagation retries")
   count += 1
  }
  do {
   let (c,_,e)=setup();try await login(c)
   e.failures=Array(repeating:StoreProductDiagnostic(license:true),count:5)
   do { _=try await c.acquireFreeAppAndDownload(MirsaStoreApp());preconditionFailure("must exhaust") } catch is StoreProductDiagnostic {}
   expect(e.calls == 5 && e.acquisitions == 1,"retry budget exactly three after buy")
   count += 1
  }
  do {
   let (c,_,e)=setup();try await login(c);e.failures=[StoreProductDiagnostic(license:true)]
   do { _=try await c.downloadOwnedApp(MirsaStoreApp());preconditionFailure("no silent buy") } catch is StoreProductDiagnostic {}
   expect(e.calls == 1 && e.acquisitions == 0,"owned never acquires")
   count += 1
  }
  do {
   let (c,_,e)=setup();try await login(c);e.failures=[StoreProductDiagnostic(expired:true)]
   async let first=c.downloadOwnedApp(MirsaStoreApp())
   async let second=c.downloadOwnedApp(MirsaStoreApp())
   _=try await (first,second)
   expect(e.authCalls == 2 && e.calls == 3,"concurrent downloads serialize one refresh")
   count += 1
  }
  do {
   let (c,_,e)=setup();try await login(c)
   _=try await c.acquireFreeAppAndDownload(MirsaStoreApp())
   expect(e.acquisitions == 0 && e.calls == 1,"valid manifest must not buy")
   count += 1
  }
  do {
   let (c,v,e)=setup()
   _=try await c.signIn(email:"owner@example.test",password:"secret",rememberPassword:false)
   expect(try! v.read("reauth") == nil,"opt out must not store a credential")
   e.failures=[StoreProductDiagnostic(expired:true)]
   try await expired { try await c.downloadOwnedApp(MirsaStoreApp()) }
   expect(e.authCalls == 1,"opt out forbids silent login")
   count += 1
  }
  do {
   let (c,v,e)=setup();try await login(c)
   try await c.setRememberPassword(false)
   expect(try! v.read("reauth") == nil,"turning off deletes the credential immediately")
   e.failures=[StoreProductDiagnostic(expired:true)]
   try await expired { try await c.downloadOwnedApp(MirsaStoreApp()) }
   expect(e.authCalls == 1,"turning off forbids a later silent login")
   count += 1
  }
  print("PASS \(count) production actor offline recovery scenarios")
 }
}
