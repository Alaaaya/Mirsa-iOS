#!/usr/bin/env python3
"""Compile actual secret-free policy. No credentials, transport or mock import receipts."""
import os, pathlib, subprocess, tempfile, unittest
ROOT = pathlib.Path(__file__).resolve().parents[2]
MAIN = r'''
import Foundation
var checks = 0
func check(_ value: @autoclosure () -> Bool, _ name: String) {
    checks += 1
    if !value() { fatalError(name) }
}
func bytes(_ n: UInt8 = 1) -> Data { Data(repeating: n, count: 32) }
func pending(_ p: MirsaHandoffConsentPolicy, id: Data = bytes(), epoch: UUID? = nil,
             generation: UInt64? = nil, transcript: Data = bytes(2), target: Data = bytes(3),
             policy: Data = bytes(4), created: UInt64 = 100, expiry: UInt64 = 500,
             deadline: Double = 500) -> MirsaHandoffPending {
    MirsaHandoffPending(requestID: id, processEpoch: epoch ?? p.epoch,
        generation: generation ?? p.generation, transcriptDigest: transcript,
        targetDigest: target, policyDigest: policy, createdUTC: created,
        expiresUTC: expiry, monotonicDeadline: deadline)
}
func active() -> MirsaHandoffConsentPolicy {
    let p = MirsaHandoffConsentPolicy()
    p.environment(active: true, protectedDataAvailable: true)
    return p
}
func offer(_ p: MirsaHandoffConsentPolicy) -> MirsaHandoffPending {
    let value = pending(p)
    check(p.offer(value, utc: 110, monotonic: 110), "offer")
    return value
}
let inactive = MirsaHandoffConsentPolicy()
check(!inactive.offer(pending(inactive), utc: 110, monotonic: 110), "default deny")
for field in 0..<10 {
    let p = active(), original = offer(p)
    let changed: MirsaHandoffPending
    switch field {
    case 0: changed = pending(p, id: bytes(8))
    case 1: changed = pending(p, epoch: UUID())
    case 2: changed = pending(p, generation: 10)
    case 3: changed = pending(p, transcript: bytes(8))
    case 4: changed = pending(p, target: bytes(8))
    case 5: changed = pending(p, policy: bytes(8))
    case 6: changed = pending(p, created: 99)
    case 7: changed = pending(p, expiry: 499)
    case 8: changed = pending(p, deadline: 499)
    default: changed = pending(p, id: Data())
    }
    check(p.approve(exact: changed, utc: 111, monotonic: 111) == nil, "changed field")
    check(p.pending == nil, "changed invalidates")
    check(p.approve(exact: original, utc: 111, monotonic: 111) == nil, "stale callback")
}
for mode in 0..<7 {
    let p = active(), original = offer(p)
    let token = p.approve(exact: original, utc: 111, monotonic: 111)!
    switch mode {
    case 0: p.deny()
    case 1: p.revoke()
    case 2: p.environment(active: false, protectedDataAvailable: true)
    case 3: p.environment(active: true, protectedDataAvailable: false)
    case 4: p.willSuspend()
    case 5: check(!p.consume(token, exact: pending(p, target: bytes(8)), utc: 112, monotonic: 112), "failed first use")
    default: break
    }
    let accepted = p.consume(token, exact: original, utc: mode == 6 ? 500 : 112, monotonic: 112)
    check(!accepted, "invalidated token")
    check(!p.consume(token, exact: original, utc: 112, monotonic: 112), "reuse")
}
do {
    let p = active(), original = offer(p)
    let token = p.approve(exact: original, utc: 111, monotonic: 111)!
    check(!p.consume(token, exact: original, utc: 111, monotonic: 501), "monotonic expiry despite wall rollback")
}
do {
    let p = active(), original = offer(p)
    let token = p.approve(exact: original, utc: 111, monotonic: 111)!
    let restarted = active()
    check(!restarted.consume(token, exact: original, utc: 112, monotonic: 112), "restart")
    check(!restarted.offer(original, utc: 112, monotonic: 112), "old epoch")
}
do {
    let p = active(), old = offer(p)
    p.deny()
    check(!p.offer(old, utc: 112, monotonic: 112), "rejected replay")
    let fresh = pending(p, id: bytes(9))
    check(p.offer(fresh, utc: 112, monotonic: 112), "fresh explicit retry")
    let token = p.approve(exact: fresh, utc: 113, monotonic: 113)!
    check(p.consume(token, exact: fresh, utc: 114, monotonic: 114), "policy token consumed not import")
    check(!p.consume(token, exact: fresh, utc: 114, monotonic: 114), "one use")
}
for invalid in 0..<6 {
    let p = active()
    let value: MirsaHandoffPending
    switch invalid {
    case 0: value = pending(p, expiry: 100)
    case 1: value = pending(p, expiry: 701)
    case 2: value = pending(p, created: UInt64.max, expiry: UInt64.max)
    case 3: value = pending(p, deadline: .infinity)
    case 4: value = pending(p, deadline: 800)
    default: value = pending(p, target: Data())
    }
    check(!p.offer(value, utc: 110, monotonic: 110), "invalid bounds")
}
let repair = UUID()
func relationship(host: Data = bytes(1), hostID: String = "host", peer: Data = bytes(2),
                  peerID: String = "peer", udid: String = "device", team: String = "TEAM",
                  target: Data = bytes(3), policy: Data = bytes(4), key: Data = bytes(5),
                  repairGeneration: UUID? = repair) -> MirsaHandoffRelationship {
    MirsaHandoffRelationship(hostKey: host, hostIdentifier: hostID, peerKey: peer,
        peerIdentifier: peerID, peerUDID: udid, team: team, stableTargetDigest: target,
        policyDigest: policy, certificateSPKIDigest: key, localRepairGeneration: repairGeneration)
}
let base = relationship()
check(MirsaHandoffRelationship.compare(base, relationship()) == .sameRelationship,
      "same already-validated key cert rotation policy only")
for changed in [relationship(host: bytes(9)), relationship(hostID: "other"),
                relationship(peer: bytes(9)), relationship(peerID: "other"),
                relationship(udid: "other"),
                relationship(key: bytes(9)), relationship(repairGeneration: UUID())] {
    check(MirsaHandoffRelationship.compare(base, changed) == .needsConsent, "changed relationship")
}
for changed in [relationship(team: "OTHER"), relationship(target: bytes(9)), relationship(policy: bytes(9))] {
    check(MirsaHandoffRelationship.compare(base, changed) == .unsupported, "identity migration stop")
}
check(MirsaHandoffRelationship.compare(base, relationship(repairGeneration: nil)) == .unsupported,
      "unobservable external repair unsupported")
let unrelated = ["ordinary": "unchanged"]
let p = active()
_ = offer(p)
p.revoke()
check(p.pending == nil && unrelated == ["ordinary": "unchanged"], "scoped revoke")
print("PASS \(checks) secret-free checks. No import or runtime authority.")
'''
class ConsentPolicyTests(unittest.TestCase):
    def test_actual_policy(self):
        compiler = os.environ.get("SWIFTC", "swiftc")
        with tempfile.TemporaryDirectory() as folder:
            main = pathlib.Path(folder) / "main.swift"
            main.write_text(MAIN)
            binary = pathlib.Path(folder) / "policy"
            subprocess.run([compiler, "-swift-version", "5", str(ROOT / "ios-app/Apps/MirsaHandoffConsentPolicy.swift"), str(main), "-o", str(binary)], check=True)
            subprocess.run([str(binary)], check=True)

    def test_disabled_wiring_and_copy(self):
        policy = (ROOT / "ios-app/Apps/MirsaHandoffConsentPolicy.swift").read_text()
        sheet = (ROOT / "ios-app/Apps/MirsaHandoffConsentSheet.swift").read_text()
        settings = (ROOT / "ios-app/Apps/AppsView.swift").read_text()
        native = (ROOT / "ios-app/Apps/MirsaNativeRefresh.swift").read_text()
        for forbidden in ["SecItem", "UserDefaults", "Keychain", "URLSession", "UIPasteboard", "Codable", "CryptoKit", "private_key"]:
            self.assertNotIn(forbidden, "\n".join(line.split("//")[0] for line in policy.splitlines()))
        # Self-renewal uses Mirsa's own session; it must never consume the a-Shell handoff.
        for handoff in ["MirsaNativeHandoff", "MirsaHandoffConsent", "handoffName", "Keychain."]:
            self.assertNotIn(handoff, native)
        self.assertIn("@Published private(set) var pending", sheet)
        self.assertNotIn("pending =", sheet.replace("pending = nil", ""))
        self.assertIn(".tint(.purple).disabled(true)", sheet)
        self.assertIn(".disabled(true) // No enrollment", settings)
        self.assertIn("protectedDataWillBecomeUnavailableNotification", sheet)
        for exact in ["ربط مرسى مع a-Shell", "إذا رفضت، لازم تجدد مرسى من a-Shell كل 7 أيام بإيدك، وإلا بيوقف.", "التجديد التلقائي مو مفعّل، جدّد من a-Shell أو شغّل أمر الربط مرة تانية", "إلغاء ربط التجديد التلقائي"]:
            self.assertIn(exact, sheet)
        self.assertEqual(sheet.count("static var warning"), 1)
        self.assertGreaterEqual(sheet.count("ckb:"), 7)
        self.assertGreaterEqual(sheet.count("kmr:"), 7)

if __name__ == "__main__":
    unittest.main()
