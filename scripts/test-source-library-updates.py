#!/usr/bin/env python3
"""Run actual Foundation Swift model tests, plus integration routing/identity guard checks."""
import os
import sys
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
def read(name):
    return (root / name).read_text()
model = read("ios-app/Apps/SourceAppProvenance.swift")
engine = read("ios-app/Apps/SourceLibraryUpdates.swift")
store = read("ios-app/Apps/AppsStore.swift")
extras = read("ios-app/Apps/AppsExtras.swift")
sources = read("ios-app/Apps/SourcesTab.swift")
ota = read("ios-app/Apps/CertificateOTA.swift")
view = read("ios-app/Apps/AppsView.swift")
folder = read("ios-app/Apps/SignedAppsFolder.swift")
checks = [
    'await importIPA(from: file, source: source)' in extras,
    'sourceURL: currentSource.url' in sources,
    'source: provenance' in sources,
    'sourceProvenance: p.sourceProvenance' in store,
    'source: p.sourceProvenance, sourceBundleID: p.sourceBundleID ?? p.bundleID' in view,
    'sourceBundleID: p.sourceBundleID ?? p.bundleID, sourceProvenance: p.sourceProvenance' in store,
    'autoUpdatePendingImport?.sourceProvenance' in ota,
    'PersonalAppsLibrary.shared.apps.first(where:' in ota,
    'SourceSignedReceipt.capture(' in ota,
    'installIntent: .updateInstall' in engine,
    'receipt.signedBundleID' in engine and 'receipt.certificateFingerprint' in engine,
    'options.version = nil' in engine,
    'result.installed' in engine,
    'SourcesStore.shared' in engine and 'sources.sources.contains' in engine,
    'candidate.validatesDownloaded(bundleID:' in engine,
    'options.bundleID = receipt.signedBundleID' in engine,
    'explicitIntent: updateIdentity == nil ? nil : "updateInstall"' in store,
    'mergeEntitlements: mergeEntitlements' in store,
    'let mergeEntitlements = SigningEntitlementsPrefs.isOn(app.id)' in store,
    'if renewal == nil && updateIdentity == nil && errorOffersLocalDevVPN' in store,
    'await sourceUpdates.refresh' in view and '.refreshable' in view,
    'await sourceUpdates.refresh' in folder and '.refreshable' in folder,
    'SourceLibraryUpdateButton' in folder and 'Text("تحديث")' in engine,
    'SourceUpdateAssets/' in engine and 'treeDigest(target) == before' in engine,
]
assert all(checks), f"integration guard failures: {[i for i, ok in enumerate(checks) if not ok]}"
for prohibited in ["Timer(", "scheduledTimer", "BGTaskScheduler", "uninstall(", "removeApp("]:
    assert prohibited not in engine, prohibited
update = store.split("func updateFromSource(", 1)[1].split("// MARK: Real apps", 1)[0]
assert update.index('installAsReal(&app') < update.index('rename(staged.path, canonical.path)')
assert update.index('containerSign(appDir: path)') < update.index('moveItem(at: destination, to: previous)')
assert 'removeItem(at: destination)' not in update

swiftc = os.environ.get("SWIFTC") or shutil.which("swiftc")
if not swiftc:
    raise SystemExit("swiftc required; source-only assertions are not a test pass")
with tempfile.TemporaryDirectory(prefix="source-library-tests-") as tmp:
    tmp = Path(tmp)
    managed = store[store.index("enum AppLocation:"):store.index("/// An imported IPA")]
    (tmp / "Models.swift").write_text("import Foundation\n" + managed)
    test = root / "tests/SourceLibraryUpdatesTests.swift"
    names = ["testNumericVersionsAndNoDowngrades", "testExactSourceNotBundleGuess",
             "testAmbiguousAndRemovedSourceFailClosed", "testDownloadedIdentityAndVersionAreValidatedBeforeEditing",
             "testProvenanceRoundTripPreservesExactURLs",
             "testLegacyManagedLibraryUnknownAndIdentityUnchanged", "testPersonalLibraryMigrationAndRoundTrip"]
    (tmp / "main.swift").write_text("import XCTest\nXCTMain([testCase([\n" +
        ",\n".join(f'("{n}", SourceLibraryUpdatesTests.{n})' for n in names) + "\n])])\n")
    test_flags = []
    if sys.platform == "darwin":
        developer = subprocess.check_output(["xcode-select", "-p"], text=True).strip()
        frameworks = str(Path(developer) / "Platforms/MacOSX.platform/Developer/Library/Frameworks")
        test_flags = ["-F", frameworks, "-Xlinker", "-rpath", "-Xlinker", frameworks]
    subprocess.run([swiftc, *test_flags, "-swift-version", "5", str(root / "ios-app/Apps/SourceAppProvenance.swift"),
                    str(root / "ios-app/Apps/PersonalLibraryApp.swift"), str(tmp / "Models.swift"),
                    str(test), str(tmp / "main.swift"), "-o", str(tmp / "tests")], check=True)
    subprocess.run([str(tmp / "tests")], check=True)
    changed = ["AppsStore.swift", "AppsExtras.swift", "AppsView.swift", "PersonalAppsHub.swift",
               "PersonalLibraryApp.swift", "SourcesTab.swift", "SourceAppProvenance.swift",
               "SourceLibraryUpdates.swift", "SignedAppsFolder.swift", "CertificateOTA.swift"]
    for name in changed:
        subprocess.run([swiftc, "-frontend", "-parse", str(root / "ios-app/Apps" / name)], check=True)
print("PASS: seven Swift model tests, integration guards, Swift parsing")
