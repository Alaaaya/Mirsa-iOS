#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/Sources/MirsaStoreKit" "$WORK/Tests/MirsaStoreKitTests"
cp "$ROOT"/ios-app/AppStore/*.swift "$WORK/Sources/MirsaStoreKit/"
# Compile the production decryption dependencies in the standalone test module.
cp "$ROOT/ios-app/Discovery/DiscoveryArchive.swift" "$WORK/Sources/MirsaStoreKit/"
for source in BundlePathGuard BundleFileModel MachOViewer; do
    cp "$ROOT/ios-app/Apps/$source.swift" "$WORK/Sources/MirsaStoreKit/"
done
# SwiftPM uses a Clang module instead of the application's bridging header.
mkdir -p "$WORK/Sources/MirsaFairPlayCore/include"
cp "$ROOT/ios-app/AppStore/FairPlayDecrypt.c" "$WORK/Sources/MirsaFairPlayCore/"
cp "$ROOT/ios-app/AppStore/FairPlayDecrypt.h" "$WORK/Sources/MirsaFairPlayCore/include/"
python3 - "$WORK/Sources/MirsaStoreKit/FairPlayDecryptor.swift" <<'IMPORT'
from pathlib import Path
import sys
p = Path(sys.argv[1])
p.write_text("import MirsaFairPlayCore\n" + p.read_text())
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
        .target(name: "MirsaFairPlayCore"),
        .target(name: "MirsaStoreKit", dependencies: [
            "MirsaFairPlayCore",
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
command = ["swift", "build", "--build-tests"] if os.environ.get("MIRSA_PACKAGE_BUILD_ONLY") == "1" else ["swift", "test", "--parallel"]
process = subprocess.Popen(command, start_new_session=True)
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
