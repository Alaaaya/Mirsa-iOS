#!/usr/bin/env python3
"""Compile and execute the production request expression and intent type."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
source = (root / "ios-app/Apps/PersonalCertificateView.swift").read_text()
start = source.index('        let request: [String: Any] = try RuntimeOriginalIPA.diagnosticSpan("pre-sign-build-request-and-extra-profiles")')
end = source.index("        try control.checkpoint()", start)
request = source[start:end]
assert "installIntent: PersonalSigningInstallIntent43 = .signOnly" in source
# Detached and OTA callers do not assert a fresh/update installation decision.
for file in ["SigningQueue.swift", "CertificateOTA.swift"]:
    assert "installIntent:" not in (root / "ios-app/Apps" / file).read_text()
harness = """
import Foundation
struct Options {
 var bundleID: String? = nil
 var removeExtensions = false, removeWatchApp = false, removeAppClips = false
 var strictProfile = false, removeEmbeddedProfile = false, mergeEntitlements = false
 var additionalProfiles: [Data] = []
}
enum RuntimeOriginalIPA {
 static func diagnosticSpan<T>(_ name: String, _ body: () throws -> T) rethrows -> T { try body() }
}
func customEntitlementsPath(_ options: Options, stage: URL) throws -> String { "" }
func payload(_ installIntent: PersonalSigningInstallIntent43 = .signOnly,
             pairingPath: String = "", cachedUDID: String? = nil) throws -> [String: Any] {
 let app = URL(fileURLWithPath: "/fixture/App.app")
 let profile = URL(fileURLWithPath: "/fixture/profile.mobileprovision")
 let stage = URL(fileURLWithPath: "/fixture/stage")
 let key = Data([1,2]), certificate = Data([3,4])
 let options = Options()
 let allowEncryptedSigning = false
 REQUEST
 let data = try JSONSerialization.data(withJSONObject: request)
 return try JSONSerialization.jsonObject(with: data) as! [String: Any]
}
let ordinary = try payload()
precondition(ordinary["install_intent"] as? String == "signOnly")
precondition(ordinary["pairing_path"] as? String == "")
for intent in PersonalSigningInstallIntent43.allCases {
 for path in ["", "/fixture/actual-pairing.plist"] {
  let result = try payload(intent, pairingPath: path, cachedUDID: "fixture-cached-device")
  precondition(result["install_intent"] as? String == intent.rawValue)
  precondition(result["pairing_path"] as? String == path)
  precondition(result["operation"] as? String == "personal_sign")
  precondition(result["cached_udid"] as? String == "fixture-cached-device")
  precondition(result["private_key"] as? String == "AQI=")
  precondition(result["profiles"] as? [String] == [])
 }
}
precondition(PersonalSigningInstallIntent43(rawValue: "updateinstall") == nil)
precondition(PersonalSigningInstallIntent43(rawValue: "fresh") == nil)
print("PASS production request: default signOnly, all three exact intents, empty/real pairing paths, cached UDID independent, preserved payload")
""".replace(" REQUEST", request)
with tempfile.TemporaryDirectory(prefix="intent43-") as tmp:
    file = Path(tmp) / "main.swift"
    file.write_text((root / "ios-app/Apps/PersonalSigningInstallIntent43.swift").read_text() + harness)
    swiftc = os.environ.get("SWIFTC", "swiftc")
    binary = Path(tmp) / "intent-tests"
    subprocess.run([swiftc, "-swift-version", "5", str(file), "-o", str(binary)], check=True, timeout=120)
    subprocess.run([str(binary)], check=True, timeout=15)
    subprocess.run([swiftc, "-frontend", "-parse", str(root / "ios-app/Apps/PersonalCertificateView.swift")], check=True, timeout=60)
