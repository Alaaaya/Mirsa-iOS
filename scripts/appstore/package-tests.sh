#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
# Patch #80: the two launch-host fixture IPAs are referenced by project.yml
# (MirsaTests resources) but were never committed to git. Generate them
# here — this script runs before xcodegen in unsigned-ipa.yml — so the
# Xcode project generation finds them. Skipped when the iOS SDK is
# unavailable (workflows that only run the backend tests do not need them).
if [ ! -f "$ROOT/tests/fixtures/generic-injection25/GenericLaunch25Fixture.ipa" ] || [ ! -f "$ROOT/tests/fixtures/exact-hooks25/ExactLaunch25Fixture.ipa" ]; then
  if xcrun --sdk iphoneos clang --version >/dev/null 2>&1; then
    cd "$ROOT"
    mkdir -p build/GenericLaunch/Payload/GenericLaunch25.app
    xcrun --sdk iphoneos clang -target arm64-apple-ios18.0 -fobjc-arc tests/fixtures/generic-injection25/LaunchHost.m -framework UIKit -framework Foundation -Wl,-headerpad,4096 -o build/GenericLaunch/Payload/GenericLaunch25.app/GenericLaunch25
    python3 - <<'PY'
import pathlib,plistlib
app=pathlib.Path('build/GenericLaunch/Payload/GenericLaunch25.app')
(app/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier='com.mirsa.ci.genericlaunch25',CFBundleExecutable='GenericLaunch25',CFBundlePackageType='APPL',CFBundleVersion='1',CFBundleShortVersionString='1.0')))
PY
    codesign --force --sign - build/GenericLaunch/Payload/GenericLaunch25.app
    (cd build/GenericLaunch && zip -q -r ../../tests/fixtures/generic-injection25/GenericLaunch25Fixture.ipa Payload)
    mkdir -p build/ExactLaunch/Payload/ExactLaunch25.app
    xcrun --sdk iphoneos clang -target arm64-apple-ios18.0 -fobjc-arc tests/fixtures/exact-hooks25/ExactLaunch25.m -framework UIKit -framework Foundation -Wl,-headerpad,4096 -o build/ExactLaunch/Payload/ExactLaunch25.app/ExactLaunch25
    python3 - <<'PY25'
import pathlib,plistlib,hashlib
for name,digest in [('Alaa','04afc06b8a95d5ef1761bfa221bd1386f8762452970226d3c1ff64a4642d6565'),('MirsaHookTest','58e1161b49abb5ff332d6d9a368ab2d04c83a67d904b4cd5e92360b807b88997')]:
    assert hashlib.sha256(pathlib.Path('tests/fixtures/exact-hooks25/'+name+'.dylib').read_bytes()).hexdigest()==digest
app=pathlib.Path('build/ExactLaunch/Payload/ExactLaunch25.app')
info=dict(CFBundleIdentifier='com.mirsa.ci.exactlaunch25',CFBundleExecutable='ExactLaunch25',CFBundlePackageType='APPL',CFBundleVersion='1',CFBundleShortVersionString='1.0',CFBundleSupportedPlatforms=['iPhoneOS'],LSRequiresIPhoneOS=True,UILaunchScreen={},UIApplicationSceneManifest={'UIApplicationSupportsMultipleScenes':False,'UISceneConfigurations':{'UIWindowSceneSessionRoleApplication':[{'UISceneConfigurationName':'Exact25','UISceneDelegateClassName':'ExactScene25'}]}})
(app/'Info.plist').write_bytes(plistlib.dumps(info))
PY25
    codesign --force --sign - build/ExactLaunch/Payload/ExactLaunch25.app
    (cd build/ExactLaunch && zip -q -r ../../tests/fixtures/exact-hooks25/ExactLaunch25Fixture.ipa Payload)
  else
    echo "Patch #80: iOS SDK unavailable, skipping fixture generation (backend tests do not need them)." >&2
  fi
fi
mkdir -p "$WORK/Sources/MirsaStoreKit" "$WORK/Tests/MirsaStoreKitTests"
cp "$ROOT"/ios-app/AppStore/*.swift "$WORK/Sources/MirsaStoreKit/"
# Patch #80: FairPlayDecryptor.swift needs symbols that live outside
# ios-app/AppStore — copy the four Swift files that define them.
cp "$ROOT/ios-app/Discovery/DiscoveryArchive.swift" "$WORK/Sources/MirsaStoreKit/"
cp "$ROOT/ios-app/Apps/BundlePathGuard.swift" "$WORK/Sources/MirsaStoreKit/"
cp "$ROOT/ios-app/Apps/MachOViewer.swift" "$WORK/Sources/MirsaStoreKit/"
cp "$ROOT/ios-app/Apps/BundleFileModel.swift" "$WORK/Sources/MirsaStoreKit/"
# Patch #80: mirsa_fp_decrypt_macho is C — a C file cannot be copied into a
# Swift target. Ship it as its own C target (CFairPlayDecrypt) with a public
# header, and import it from FairPlayDecryptor.swift below.
mkdir -p "$WORK/Sources/CFairPlayDecrypt/include"
cp "$ROOT/ios-app/AppStore/FairPlayDecrypt.c" "$WORK/Sources/CFairPlayDecrypt/"
cp "$ROOT/ios-app/AppStore/FairPlayDecrypt.h" "$WORK/Sources/CFairPlayDecrypt/include/"
python3 - "$WORK/Sources/MirsaStoreKit/FairPlayDecryptor.swift" <<'IMPORT'
import sys
from pathlib import Path
p=Path(sys.argv[1]); s=p.read_text()
assert 'mirsa_fp_decrypt_macho' in s and 'import CFairPlayDecrypt' not in s
p.write_text(s.replace('import Security\n', 'import Security\nimport CFairPlayDecrypt\n', 1))
IMPORT
cp "$ROOT/tests/StoreClientTests.swift" "$WORK/Tests/MirsaStoreKitTests/"
cp "$ROOT/tests/StoreRangeLogicTests.swift" "$WORK/Tests/MirsaStoreKitTests/"
cp "$ROOT/tests/StoreResumableDownloadTests.swift" "$WORK/Tests/MirsaStoreKitTests/"
cp "$ROOT/tests/StoreServerTransportTests.swift" "$WORK/Tests/MirsaStoreKitTests/"
cp "$ROOT/tests/StoreServerClientTests.swift" "$WORK/Tests/MirsaStoreKitTests/"
cp "$ROOT/ios-app/Apps/RealAppDeletion.swift" "$WORK/Sources/MirsaStoreKit/"
cp "$ROOT/tests/RealAppDeletionTests.swift" "$WORK/Tests/MirsaStoreKitTests/"
cp "$ROOT/ios-app/Apps/ForgeChatTimeline.swift" "$WORK/Sources/MirsaStoreKit/"
# Use the real progress Codable models without the SwiftUI presentation layer.
python3 - "$ROOT/ios-app/Apps/ForgeChatBuildProgress.swift" "$WORK/Sources/MirsaStoreKit/ChatBuildProgress.swift" <<'PROGRESS'
import sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
models = source.split('/// Structured lifecycle facts only.', 1)[0]
# Lifecycle localization/rendering stays in the app target.
assert 'struct ChatBuildProgress: Codable, Equatable' in models
assert 'import SwiftUI' in models
Path(sys.argv[2]).write_text(models.replace('import SwiftUI', 'import Foundation', 1))
PROGRESS
cp "$ROOT/tests/ForgeChatTimelineTests.swift" "$WORK/Tests/MirsaStoreKitTests/"
cp "$ROOT/ios-app/Apps/UpdateNetworkPath.swift" "$WORK/Sources/MirsaStoreKit/"
cp "$ROOT/tests/UpdateNetworkPathTests.swift" "$WORK/Tests/MirsaStoreKitTests/"
cp "$ROOT/ios-app/Apps/InjectionMethod.swift" "$WORK/Sources/MirsaStoreKit/"
sed 's/@testable import Mirsa$/@testable import MirsaStoreKit/' "$ROOT/tests/InjectionMethodStoreTests.swift" > "$WORK/Tests/MirsaStoreKitTests/InjectionMethodStoreTests.swift"
cp "$ROOT/ios-app/Apps/MirsaManagedTmp.swift" "$WORK/Sources/MirsaStoreKit/"
cp "$ROOT/ios-app/Apps/MirsaContainerCleanup.swift" "$WORK/Sources/MirsaStoreKit/"
sed 's/@testable import Mirsa/@testable import MirsaStoreKit/' "$ROOT/tests/MirsaContainerCleanupTests.swift" > "$WORK/Tests/MirsaStoreKitTests/MirsaContainerCleanupTests.swift"
python3 "$ROOT/scripts/appstore/source-test-harness.py" "$WORK"
python3 "$ROOT/scripts/appstore/public-gate-harness-tests.py"
python3 "$ROOT/scripts/appstore/public-gate-test-harness.py" "$WORK"
python3 "$ROOT/scripts/appstore/chat-length-test-harness.py" "$WORK"
export MIRSA_SOURCE_FIXTURES="$WORK/source-fixtures"
# UI localization is outside this standalone backend package.
cat > "$WORK/Sources/MirsaStoreKit/TestLocalization.swift" <<'SWIFT'
func tr(_ en: String, _ ar: String, ckb: String, kmr: String) -> String { en }
func personalText(_ en: String, _ ar: String) -> String { en }
func storeText(_ en: String, _ ar: String, de: String, ckb: String, kmr: String) -> String { en }
SWIFT
cat > "$WORK/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "MirsaStoreKit", platforms: [.macOS(.v14), .iOS(.v18)],
    products: [.library(name: "MirsaStoreKit", targets: ["MirsaStoreKit"])],
    dependencies: [
        .package(path: "__APPLEPACKAGE_PATH__"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.20"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0")
    ],
    targets: [
        .target(name: "CFairPlayDecrypt", publicHeadersPath: "include"),
        .target(name: "MirsaStoreKit", dependencies: [
            "CFairPlayDecrypt",
            .product(name: "ApplePackage", package: "ApplePackage"),
            .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            .product(name: "Logging", package: "swift-log")
        ]),
        .testTarget(name: "MirsaStoreKitTests", dependencies: ["MirsaStoreKit",
            .product(name: "ApplePackage", package: "ApplePackage"),
            .product(name: "ZIPFoundation", package: "ZIPFoundation")
        ])
    ], swiftLanguageModes: [.v5])
SWIFT
python3 - "$WORK/Package.swift" "$ROOT/vendor/ApplePackage" <<'PYTHON'
import sys
from pathlib import Path
p=Path(sys.argv[1]);p.write_text(p.read_text().replace("__APPLEPACKAGE_PATH__", sys.argv[2]))
PYTHON
cd "$WORK"
# Bound the entire offline suite, including a wedged XCTest/continuation.
# An unsigned macOS runner must never prompt for a real Keychain or Apple login.
python3 - <<'WATCHDOG'
import os, signal, subprocess, sys
process = subprocess.Popen(["swift", "test", "--parallel"], start_new_session=True)
try:
    sys.exit(process.wait(timeout=600))
except subprocess.TimeoutExpired:
    print("Offline backend suite exceeded 600 seconds; terminating its process group.", flush=True)
    os.killpg(process.pid, signal.SIGTERM)
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait()
    sys.exit(124)
WATCHDOG
