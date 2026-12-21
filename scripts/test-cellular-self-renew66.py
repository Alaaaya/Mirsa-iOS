#!/usr/bin/env python3
"""Compile the production network gate with deterministic boundary doubles.
Tests routing prerequisites, not tunnel authentication or physical-device renewal.
"""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
store = (root / "ios-app/Apps/AppsStore.swift").read_text()
start = store.index("    func realAppNetworkReady(")
end = store.index("\n    static func busyMessage()", start)
production = store[start:end]
predicate = next(line.strip() for line in store.splitlines()
                 if line.strip().startswith("let profileOnlySelfRenewal ="))
self_body = store.split("    func installSelf(", 1)[1].split("    /// Turn the raw", 1)[0]
assert predicate == "let profileOnlySelfRenewal = source == nil && !Self.isSetupMode && !MirsaInstallMode.ownCertificate"
assert "profileOnlySelfRenewal: profileOnlySelfRenewal)" in self_body
assert self_body.index("if MirsaInstallMode.ownCertificate {") < self_body.index(predicate)
assert 'source == nil ? (returnWhenAccepted ? "selfRenew60" : "selfRenew54") : "updateInstall"' in self_body
real = store.split("    private func installAsReal(", 1)[1].split("    /// Foreground", 1)[0]
assert "guard await realAppNetworkReady(vm) else" in real
assert "profileOnlySelfRenewal:" not in real
assert "LocalDevVPN" not in production.replace("errorOffersLocalDevVPN", "")
native = (root / "ios-app/Apps/MirsaNativeRefresh.swift").read_text()
assert "LocalDevVPN" not in native
# Do not broaden four-field preflight into general installed-app authorization.
identity = (root / "rust-core/src/install_identity.rs").read_text()
assert 'return Err("Profile-only renewal is restricted to Mirsa itself.".into());' in identity
candidate = (root / "rust-core/src/native_exact_refresh.rs").read_text()
assert "installation_allowed: false" in candidate
assert '"trusted-running-installed-baseline"' in candidate
policy = (root / "ios-app/Apps/WiFiPathMonitor.swift").read_text().split("@MainActor", 1)[0].replace("import Network", "")
shim = r"""
var language = "en"
func tr5(_ en: String, _ ar: String, de: String, ckb: String, kmr: String) -> String {
 switch language { case "ar": return ar; case "de": return de; case "ckb": return ckb; case "kmr": return kmr; default: return en }
}
final class AppViewModel {}
@MainActor final class WiFiPathMonitor {
 static let shared = WiFiPathMonitor()
 var state: WiFiPathState = .unknown
 var resolves = 0
 func resolve() async -> WiFiPathState { resolves += 1; return state }
}
enum MirsaInstallMode { static var ownCertificate = false }
@MainActor final class Store {
 static var isSetupMode = false
 var error: String?
 var errorOffersSettings = false
 var errorOffersLocalDevVPN = false
 var vpnRetry: (() -> Void)?
 var tunnelRoute = true
 var pairing = true
 var networkChecks = 0
 func networkReady(_ vm: AppViewModel?) -> Bool { networkChecks += 1; return tunnelRoute && pairing }
 func fail(_ message: String, offersSettings: Bool) { error = message; errorOffersSettings = offersSettings }
"""
checks = r"""
 func checkSelf(source: URL?) async -> Bool {
 PREDICATE
 return await realAppNetworkReady(nil, selfUpdate: true, profileOnlySelfRenewal: profileOnlySelfRenewal)
 }
}
@main struct Runner {
 @MainActor static func main() async {
  let monitor = WiFiPathMonitor.shared
  var cases = 0
  for lang in ["en", "ar", "de", "kmr", "ckb"] {
   language = lang
   for source in [nil, URL(fileURLWithPath: "/tmp/update.app")] as [URL?] {
    for setup in [false, true] {
     for ownCert in [false, true] {
      Store.isSetupMode = setup; MirsaInstallMode.ownCertificate = ownCert
      let profileOnly = source == nil && !setup && !ownCert
      for path in [WiFiPathState.wifi, .notWifi, .unknown] {
       for tunnel in [false, true] {
        for pairing in [false, true] {
         let s = Store(); s.tunnelRoute = tunnel; s.pairing = pairing
         s.vpnRetry = {}
         monitor.state = path; monitor.resolves = 0
         let result = await s.checkSelf(source: source)
         precondition(result == ((profileOnly || path == .wifi) && tunnel && pairing))
         precondition(monitor.resolves == (profileOnly ? 0 : 1))
         precondition(s.vpnRetry == nil)
         if !profileOnly && path != .wifi {
          precondition(s.networkChecks == 0 && !s.errorOffersLocalDevVPN)
          precondition(s.errorOffersSettings == (path == .notWifi))
         } else {
          precondition(s.networkChecks == 1)
          precondition(s.errorOffersLocalDevVPN == (!tunnel || !pairing))
          precondition(!s.errorOffersSettings)
         }
         if let message = s.error {
          precondition(!message.contains("LocalDevVPN"))
          if profileOnly { precondition(!message.contains("Wi-Fi") && !message.contains("واي فاي")) }
         }
         cases += 1
        }
       }
      }
     }
    }
   }
  }
  // All other Apple ID callers use the full-install default, never this bypass.
  for path in [WiFiPathState.wifi, .notWifi, .unknown] {
   let s = Store(); monitor.state = path; monitor.resolves = 0
   let result = await s.realAppNetworkReady(nil)
   precondition(result == (path == .wifi) && monitor.resolves == 1)
   cases += 1
  }
  print("PASS production network gate and exact self-route predicate, \(cases) cases across five languages; no device proof")
 }
}
""".replace("PREDICATE", predicate)
with tempfile.TemporaryDirectory(prefix="mirsa66-network-") as tmp:
    p = Path(tmp)
    (p / "main.swift").write_text(policy + shim + production + checks)
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-parse-as-library",
                    str(p / "main.swift"), "-o", str(p / "test")], check=True)
    subprocess.run([str(p / "test")], check=True)
print("PASS full-install gate retained, renewal restrictions and candidate-only guard intact")
