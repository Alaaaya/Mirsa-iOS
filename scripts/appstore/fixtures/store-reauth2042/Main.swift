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
   expect(try! v.read("account") != nil,"expired account retained")
   expect(try! v.read("reauth") != nil,"expired credential retained")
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
   do { _=try await c.downloadOwnedApp(MirsaStoreApp());preconditionFailure("identity mismatch accepted") } catch {}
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
  do {
   let (c,v,_)=setup();try await login(c)
   let bytes=v.data
   let engine=ApplePackageStoreEngine()
   let restarted=MirsaStoreClient(vault:v,engine:engine,defaults:UserDefaults(suiteName:UUID().uuidString)!)
   v.failRead=true
   do { _=try await restarted.currentAccount();preconditionFailure("locked storage accepted") } catch MirsaStoreError.keychain(_) {}
   expect(v.data == bytes,"locked storage modified credentials")
   v.failRead=false
   let restored=try await restarted.currentAccount()
   expect(restored != nil,"retry did not restore account")
   expect(engine.authCalls == 0,"storage retry triggered login")
   count += 1
  }
  do {
   let (_,v,_)=setup();v.data["account"]=Data("invalid fixture".utf8);v.data["reauth"]=Data("keep".utf8)
   let bytes=v.data
   let restarted=MirsaStoreClient(vault:v,engine:ApplePackageStoreEngine(),defaults:UserDefaults(suiteName:UUID().uuidString)!)
   do { _=try await restarted.currentAccount();preconditionFailure("malformed account accepted") } catch is DecodingError {}
   expect(v.data["account"] == bytes["account"] && v.data["reauth"] == bytes["reauth"],"malformed data removed credentials")
   count += 1
  }
  do {
   let (c,v,_)=setup();try await login(c);v.data["authenticationRequired"]=Data([1])
   let account=v.data["account"], credential=v.data["reauth"]
   let engine=ApplePackageStoreEngine()
   let restarted=MirsaStoreClient(vault:v,engine:engine,defaults:UserDefaults(suiteName:UUID().uuidString)!)
   do { _=try await restarted.currentAccount();preconditionFailure("rejected token accepted after restart") } catch MirsaStoreSessionError.sessionExpired {}
   try await expired { try await restarted.downloadOwnedApp(MirsaStoreApp()) }
   expect(engine.authCalls == 0 && engine.calls == 0,"rejected token reached commerce")
   await restarted.cancelVerification()
   expect(v.data["account"] == account && v.data["reauth"] == credential,"cancel verification deleted credentials")
   try await restarted.signOut()
   expect(v.data["account"] == nil && v.data["reauth"] == nil,"explicit logout failed to remove credentials")
   count += 1
  }
  do {
   let (c,v,e)=setup();try await login(c)
   let account=v.data["account"], credential=v.data["reauth"]
   e.failures=[StoreProductDiagnostic(expired:true)];e.authFailure=MirsaStoreError.serviceUnavailable
   do { _=try await c.downloadOwnedApp(MirsaStoreApp());preconditionFailure("transport failure accepted") } catch {}
   let before=try JSONDecoder().decode(Account.self,from:account!)
   let after=try JSONDecoder().decode(Account.self,from:v.data["account"]!)
   expect(after.email == before.email && after.passwordToken == before.passwordToken && v.data["reauth"] == credential,"transport failure deleted credentials")
   e.authFailure=nil;e.failures=[StoreProductDiagnostic(expired:true)]
   _=try await c.downloadOwnedApp(MirsaStoreApp())
   count += 1
  }
  do {
   let (c,_,e)=setup();try await login(c)
   e.acquireFailures=[StoreProductDiagnostic(stage:"licence/acquire",immediate:true)]
   try await c.acquireFreeApp(MirsaStoreApp())
   expect(e.authCalls == 2 && e.acquisitions == 2,"first Get must use remembered password exactly once")
   count += 1
  }
  do {
   let (c,v,e)=setup();try await login(c)
   let saved=v.data["reauth"]
   e.acquireFailures=[StoreProductDiagnostic(stage:"licence/acquire",immediate:true),StoreProductDiagnostic(stage:"licence/acquire",immediate:true)]
   do { try await c.acquireFreeApp(MirsaStoreApp());preconditionFailure("second prompt must be manual") }
   catch is MirsaStorePurchaseAuthorization {}
   expect(e.authCalls == 2 && e.acquisitions == 2,"purchase retry is bounded")
   expect((try! JSONSerialization.jsonObject(with:v.data["reauth"]!) as! NSDictionary) == (try! JSONSerialization.jsonObject(with:saved!) as! NSDictionary) && v.data["authenticationRequired"] == nil,"manual purchase prompt preserves sign-in")
   count += 1
  }
  do {
   let (c,v,e)=setup();try await login(c);try v.remove("reauth")
   e.acquireFailures=[StoreProductDiagnostic(stage:"licence/acquire",immediate:true)]
   do { try await c.acquireFreeApp(MirsaStoreApp());preconditionFailure("missing saved password must be manual") }
   catch is MirsaStorePurchaseAuthorization {}
   expect(e.authCalls == 1 && e.acquisitions == 1 && v.data["authenticationRequired"] == nil,"missing password does not expire session")
   count += 1
  }
  do {
   let (c,_,e)=setup();try await login(c)
   e.failures=[StoreProductDiagnostic(license:true)]
   e.acquireFailures=[StoreProductDiagnostic(stage:"licence/acquire",immediate:true)]
   _=try await c.acquireFreeAppAndDownload(MirsaStoreApp())
   expect(e.authCalls == 2 && e.acquisitions == 2 && e.calls == 2,"combined explicit Get shares remembered retry")
   count += 1
  }
  do {
   let (c,_,e)=setup();_ = try await c.signIn(email:"owner@example.test",password:"secret",rememberPassword:false)
   e.acquireFailures=[StoreProductDiagnostic(stage:"licence/acquire",immediate:true)]
   do { try await c.acquireFreeApp(MirsaStoreApp());preconditionFailure("disabled remember must be manual") }
   catch is MirsaStorePurchaseAuthorization {}
   expect(e.authCalls == 1 && e.acquisitions == 1,"remember disabled cannot authenticate silently")
   count += 1
  }
  do {
   let (c,v,e)=setup();try await login(c);let saved=v.data
   v.failRead=true;e.acquireFailures=[StoreProductDiagnostic(stage:"licence/acquire",immediate:true)]
   do { try await c.acquireFreeApp(MirsaStoreApp());preconditionFailure("locked vault must be manual") }
   catch is MirsaStorePurchaseAuthorization {}
   expect(e.authCalls == 1 && e.acquisitions == 1 && v.data["reauth"] == saved["reauth"] && v.data["authenticationRequired"] == nil,"locked purchase vault preserves sign-in")
   count += 1
  }
  do {
   let (c,v,e)=setup();try await login(c)
   var saved=try JSONSerialization.jsonObject(with:v.data["reauth"]!) as! [String:Any]
   saved["accountID"]="999";v.data["reauth"]=try JSONSerialization.data(withJSONObject:saved)
   e.acquireFailures=[StoreProductDiagnostic(stage:"licence/acquire",immediate:true)]
   do { try await c.acquireFreeApp(MirsaStoreApp());preconditionFailure("wrong saved owner must be manual") }
   catch is MirsaStorePurchaseAuthorization {}
   expect(e.authCalls == 1 && e.acquisitions == 1,"different saved account must never authenticate")
   count += 1
  }
  print("PASS \(count) production actor offline recovery scenarios")
 }
}
