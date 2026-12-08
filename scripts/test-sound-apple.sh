#!/bin/bash
set -euo pipefail
test "$(uname -s)" = Darwin || { echo 'Apple frameworks required'; exit 1; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/mirsa-sound-apple.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/Sources/Mirsa" "$WORK/Tests/MirsaTests"
cat > "$WORK/Package.swift" <<SWIFT
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "MirsaSoundAppleFixture", platforms: [.macOS(.v13)],
    products: [.library(name: "Mirsa", targets: ["Mirsa"])],
    dependencies: [.package(path: "$ROOT/vendor/SigningMP3Codec")],
    targets: [.target(name: "Mirsa", dependencies: [.product(name: "SigningMP3Codec", package: "SigningMP3Codec")]),
              .testTarget(name: "MirsaTests", dependencies: ["Mirsa"])])
SWIFT
# Never substitute a test encoder. Build these production files unchanged.
for file in SigningSoundWorkspace SigningSoundStore SigningSoundText SigningSoundMP3 SigningSoundVoicePolicy ProjectDirectoryScan PersonalLibraryApp; do
    cp "$ROOT/ios-app/Apps/$file.swift" "$WORK/Sources/Mirsa/"
done
cp "$ROOT/scripts/sound-fixture-support/PlatformSupport.swift" "$WORK/Sources/Mirsa/"
# Include the exact production parse diagnostics now used by the sound manifest reader.
# Extract only the Foundation-only portion, not the unrelated signing/UI graph.
python3 - "$ROOT" "$WORK/Sources/Mirsa/RuntimeOriginalIPA.swift" <<'PYDIAGNOSTICS'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
source = (root / "ios-app/Apps/RuntimeArabicTranslation.swift").read_text()
start = source.index("enum RuntimeOriginalIPA {")
end = source.index("    static func manifest(", start)
pathlib.Path(sys.argv[2]).write_text("import Foundation\n" + source[start:end] + "}\n")
PYDIAGNOSTICS
cp "$ROOT/tests/SigningSoundWorkspaceTests.swift" "$WORK/Tests/MirsaTests/"
cp "$ROOT/tests/SigningSoundVoicePolicyTests.swift" "$ROOT/tests/ProjectDirectoryScanTests.swift" "$WORK/Tests/MirsaTests/"
# The sound owner may supply additional AAC XCTest files.
for file in "$ROOT"/tests/SigningSound*AACTests.swift; do
    [ ! -f "$file" ] || cp "$file" "$WORK/Tests/MirsaTests/"
done
shasum -a 256 "$WORK"/Sources/Mirsa/SigningSound*.swift
swift test --package-path "$WORK" --parallel
# Execute the real durable outbox with isolated authenticated transport substitutes.
mkdir -p "$WORK/Retry/Sources/Retry" "$WORK/Retry/Tests/RetryTests"
cat > "$WORK/Retry/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "RetryFixture", platforms: [.macOS(.v13)], targets: [.target(name: "Retry"), .testTarget(name: "RetryTests", dependencies: ["Retry"])])
SWIFT
cp "$ROOT/ios-app/Apps/RuntimeTranslationRetry.swift" "$WORK/Retry/Sources/Retry/"
cp "$ROOT/scripts/translation-retry-fixture/Support.swift" "$WORK/Retry/Sources/Retry/"
cp "$ROOT/scripts/translation-retry-fixture/RetryTests.swift" "$WORK/Retry/Tests/RetryTests/"
swift test --package-path "$WORK/Retry"
# Compile and execute the production per-artifact key/outbox code, with transport-only substitutes.
mkdir -p "$WORK/Bootstrap/Sources/Bootstrap" "$WORK/Bootstrap/Tests/BootstrapTests"
cat > "$WORK/Bootstrap/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "BootstrapFixture", platforms: [.macOS(.v13)], targets: [.target(name: "Bootstrap"), .testTarget(name: "BootstrapTests", dependencies: ["Bootstrap"])])
SWIFT
cp "$ROOT/ios-app/Apps/RuntimeTranslationBootstrap.swift" "$ROOT/scripts/bootstrap-fixture/Support.swift" "$WORK/Bootstrap/Sources/Bootstrap/"
cp "$ROOT/scripts/bootstrap-fixture/BootstrapTests.swift" "$WORK/Bootstrap/Tests/BootstrapTests/"
MIRSA_BOOTSTRAP_EXPORT="$WORK/bootstrap-export.json" swift test --package-path "$WORK/Bootstrap"
MIRSA_BOOTSTRAP_EXPORT="$WORK/bootstrap-export.json" bash "$ROOT/scripts/test-bootstrap-native-apple.sh"
