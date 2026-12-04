import os, pathlib, subprocess, tempfile, unittest
ROOT=pathlib.Path(__file__).resolve().parents[2]
MAIN=r"""
import Foundation
@main struct Test {
 @MainActor static func main() async throws {
  typealias B=MirsaHandoffBoundedValidation
  var checks=0
  func check(_ b: Bool) { checks += 1; precondition(b) }
  func rejects(_ f: () throws -> Void) {
   do { try f(); preconditionFailure("accepted") } catch { checks += 1 }
  }
  func pending(_ b: B, id: UInt8=1) -> MirsaHandoffPending {
   .init(requestID:Data(repeating:id,count:32),processEpoch:b.epoch,generation:b.generation,
    transcriptDigest:Data(repeating:2,count:32),targetDigest:Data(repeating:3,count:32),
    policyDigest:Data(repeating:4,count:32),createdUTC:100,expiresUTC:500,monotonicDeadline:450)
  }
  func start() -> (B,B.Operation,UUID) {
   let b=B(); b.environment(active:true,protectedDataAvailable:true)
   let p=pending(b); let s=UUID()
   check(b.offer(p,utc:100,monotonic:1))
   return (b,b.approve(exact:p,session:s,utc:100,monotonic:1)!,s)
  }
  let (b,o,s)=start()
  try b.checkpoint(o,session:s,utc:101,monotonic:2)
  await Task.yield()
  try b.checkpoint(o,session:s,utc:102,monotonic:3)
  var committed=0
  try b.finish(o,session:s,utc:103,monotonic:4) { committed += 1 }
  check(committed == 1)
  rejects { try b.finish(o,session:s,utc:103,monotonic:4) { committed += 1 } }
  check(committed == 1)
  for reason in 0..<7 {
   let (c,v,t)=start()
   switch reason {
    case 0: c.environment(active:false,protectedDataAvailable:true)
    case 1: c.environment(active:true,protectedDataAvailable:false)
    case 2: c.cancel()
    case 3: c.revoke()
    default: break
   }
   await Task.yield()
   rejects { try c.checkpoint(v,session:reason == 4 ? UUID() : t,
    utc:reason == 5 ? 500 : 101,monotonic:reason == 6 ? 450 : 2) }
   c.environment(active:true,protectedDataAvailable:true)
   rejects { try c.finish(v,session:t,utc:101,monotonic:2) { committed += 1 } }
  }
  check(committed == 1)
  let (c,v,t)=start()
  enum Failed: Error { case no }
  rejects { try c.finish(v,session:t,utc:101,monotonic:2) { throw Failed.no } }
  rejects { try c.finish(v,session:t,utc:101,monotonic:2) { committed += 1 } }
  let (d,w,u)=start()
  let fresh=B(); fresh.environment(active:true,protectedDataAvailable:true)
  rejects { try fresh.checkpoint(w,session:u,utc:101,monotonic:2) }
  try d.checkpoint(w,session:u,utc:101,monotonic:2) // wrong owner cannot poison genuine one
  d.cancel()
  let again=pending(d)
  check(!d.offer(again,utc:101,monotonic:2)) // replay, even after lifecycle recovery
  let next=pending(d,id:9)
  check(d.offer(next,utc:101,monotonic:2))
  let token=d.approve(exact:next,session:u,utc:101,monotonic:2)!
  let cancelled=Task { @MainActor in
    withUnsafeCurrentTask { $0?.cancel() }
    rejects { try d.checkpoint(token,session:u,utc:101,monotonic:2) }
  }
  await cancelled.value
  check(committed == 1)
  print("PASS \(checks) actual bounded operation checks. No authority or import clearance.")
 }
}
"""
class Bounded(unittest.TestCase):
 def test_production_lifecycle(self):
  with tempfile.TemporaryDirectory() as td:
   p=pathlib.Path(td)
   (p/"Main.swift").write_text(MAIN)
   subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5","-parse-as-library",
    str(ROOT/"ios-app/Apps/MirsaHandoffConsentPolicy.swift"),
    str(ROOT/"ios-app/Apps/MirsaHandoffBoundedValidation.swift"),
    str(p/"Main.swift"),"-o",str(p/"test")],check=True)
   subprocess.run([str(p/"test")],check=True)
if __name__=="__main__": unittest.main()
