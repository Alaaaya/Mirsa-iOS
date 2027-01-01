#!/usr/bin/env python3
"""Run every Mirsa Multitask, Motion, Real-Apps search/sort, German localization and Wave 1 theme XCTest on iOS Simulator (portable XCTest on Linux).

Compiles the exact production models ios-app/Apps/MirsaMultitaskCore.swift,
ios-app/Apps/MirsaMotionCore.swift and ios-app/Apps/AppsSearchSort.swift with
tests/MirsaMultitaskTests.swift, tests/MirsaMotionTests.swift and
tests/AppsSearchSortTests.swift, plus the production localization helpers with
tests/GermanLocalization361Tests.swift. Theme XCTest needs SwiftUI and runs on the
macOS Simulator only; the pre-install diagnostics XCTest needs CryptoKit and also
runs on the macOS Simulator only. No app host or network needed. (The branch-only
Multitask compile check workflow is the repo's simulator test gate for feature
branches, so it runs every model suite listed here.)"""
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT / "tests/MirsaMultitaskTests.swift"
MODEL = ROOT / "ios-app/Apps/MirsaMultitaskCore.swift"
TARGET = "MirsaMultitaskTests"
MOTION_TESTS = ROOT / "tests/MirsaMotionTests.swift"
MOTION_MODEL = ROOT / "ios-app/Apps/MirsaMotionCore.swift"
MOTION_TARGET = "MirsaMotionTests"
# Real Apps search, sort and signing-expiry buckets (stacked feature). Foundation-only
# model, no ManagedApp: the bridge lives in ExpiryDashboardView.swift.
SEARCH_TESTS = ROOT / "tests/AppsSearchSortTests.swift"
SEARCH_MODEL = ROOT / "ios-app/Apps/AppsSearchSort.swift"
SEARCH_TARGET = "AppsSearchSortTests"
GERMAN_TESTS = ROOT / "tests/GermanLocalization361Tests.swift"
GERMAN_TARGET = "GermanLocalization361Tests"
# Wave 2 pre-install signing diagnostics + streamed IPA SHA-256 tests.
# IPASHA256.swift imports CryptoKit (Apple-only), so this suite joins the
# macOS iOS-Simulator run only, like the themes suite.
DIAGNOSTICS_TESTS = ROOT / "tests/PreInstallDiagnosticsTests.swift"
DIAGNOSTICS_CORE = ROOT / "ios-app/Apps/PreInstallDiagnostics.swift"
DIAGNOSTICS_SHA = ROOT / "ios-app/Apps/IPASHA256.swift"
DIAGNOSTICS_TARGET = "PreInstallDiagnosticsTests"

# Bulk renew verification + run bookkeeping (Foundation-only model).
# InstalledProvisionExpiry.swift carries the user-facing verdict text via tr5,
# so the hostless suite supplies a minimal English shim for that helper.
VERIFY_TESTS = ROOT / "tests/ExpiryVerificationTests.swift"
VERIFY_MODELS = [
    ROOT / "ios-app/Apps/InstalledProvisionExpiry.swift",
    ROOT / "ios-app/Apps/ExpiryVerification.swift",
]
VERIFY_TARGET = "ExpiryVerificationTests"

# Wave 1 five-theme tokens + WCAG contrast / localization tests. MirsaFiveThemes.swift imports
# SwiftUI, so this suite compiles and runs on the macOS iOS-Simulator runner only.
THEME_TESTS = ROOT / "tests/FiveNewThemesTests.swift"
THEME_MODEL = ROOT / "ios-app/Apps/MirsaFiveThemes.swift"
THEME_TARGET = "FiveNewThemesTests"


def test_names(path=TESTS):
    return re.findall(r"^    func (test\w+)\(", path.read_text(), re.MULTILINE)


def diagnostics_available():
    """Pre-install diagnostics XCTest needs CryptoKit, so macOS Simulator runs it."""
    return (DIAGNOSTICS_TESTS.is_file() and DIAGNOSTICS_CORE.is_file()
            and DIAGNOSTICS_SHA.is_file() and platform.system() == "Darwin")


def verify_available():
    """Bulk-renew verification XCTest: Foundation-only, runs on every host."""
    return VERIFY_TESTS.is_file() and all(path.is_file() for path in VERIFY_MODELS)


def theme_available():
    """Wave 1 theme XCTest needs SwiftUI/UIKit, so it is part of the macOS Simulator run only."""
    return THEME_TESTS.is_file() and THEME_MODEL.is_file() and platform.system() == "Darwin"


def test_inventory():
    """(test class, test name) for every Multitask, Motion, search/sort, German
    localization, Wave 1 theme and pre-install diagnostics XCTest."""
    pairs = [(TARGET, name) for name in test_names(TESTS)]
    if MOTION_TESTS.is_file() and MOTION_MODEL.is_file():
        pairs += [(MOTION_TARGET, name) for name in test_names(MOTION_TESTS)]
    if SEARCH_TESTS.is_file() and SEARCH_MODEL.is_file():
        pairs += [(SEARCH_TARGET, name) for name in test_names(SEARCH_TESTS)]
    if GERMAN_TESTS.is_file():
        pairs += [(GERMAN_TARGET, name) for name in test_names(GERMAN_TESTS)]
    if diagnostics_available():
        pairs += [(DIAGNOSTICS_TARGET, name) for name in test_names(DIAGNOSTICS_TESTS)]
    if verify_available():
        pairs += [(VERIFY_TARGET, name) for name in test_names(VERIFY_TESTS)]
    if theme_available():
        pairs += [(THEME_TARGET, name) for name in test_names(THEME_TESTS)]
    names = [name for _, name in pairs]
    if not names or len(names) != len(set(names)):
        raise RuntimeError("Expected unique, nonempty multitask/motion/search/german/theme/diagnostics XCTest inventory")
    return pairs


def model_sources():
    sources = [MODEL, TESTS]
    if MOTION_TESTS.is_file() and MOTION_MODEL.is_file():
        sources += [MOTION_MODEL, MOTION_TESTS]
    if SEARCH_TESTS.is_file() and SEARCH_MODEL.is_file():
        sources += [SEARCH_MODEL, SEARCH_TESTS]
    return sources


def german_sources(directory):
    """Extract the production localization sources the German XCTest compiles against."""
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    app_language = (ROOT / "ios-app/Apps/AppLanguage.swift").read_text()
    marker = "/// Round globe button"
    if app_language.count(marker) != 1 or "final class AppLanguageStore" not in app_language:
        raise RuntimeError("AppLanguage.swift layout changed; cannot isolate AppLanguage/AppLanguageStore")
    (directory / "AppLanguagePortable.swift").write_text(app_language[:app_language.index(marker)])
    options = (ROOT / "ios-app/Apps/PersonalProjectOptions.swift").read_text()
    personal = re.findall(r"^func personalText\([^\n]*\n", options, re.MULTILINE)
    extras = (ROOT / "ios-app/Apps/AppsExtras.swift").read_text()
    tr_line = re.findall(r"^func tr\(_ en: String, _ ar: String\) -> String \{[^\n]*\n", extras, re.MULTILINE)
    if len(tr_line) != 1:
        raise RuntimeError("two-argument tr helper extraction changed")
    redesign = (ROOT / "ios-app/Apps/StoreRedesign.swift").read_text()
    store_start = redesign.index("func storeText(")
    store_end = redesign.index("\n}\n", store_start) + len("\n}\n")
    store_helper = redesign[store_start:store_end]
    if len(personal) != 1 or "StoreFeatureText.t(" not in store_helper:
        raise RuntimeError("localization helper extraction changed")
    (directory / "LocalizationHelpers.swift").write_text(
        personal[0] + "\n" + tr_line[0] + "\n" + store_helper + "\n")
    tests = GERMAN_TESTS.read_text().replace("@testable import Mirsa\n", "", 1)
    if "@testable import Mirsa" in tests:
        raise RuntimeError("German test import could not be stripped")
    (directory / "GermanLocalization361Tests.swift").write_text(tests)
    return [directory / "AppLanguagePortable.swift", directory / "LocalizationHelpers.swift",
            directory / "GermanLocalization361Tests.swift",
            ROOT / "ios-app/Apps/MirsaTr.swift", ROOT / "ios-app/Apps/StoreFeatureText.swift",
            ROOT / "ios-app/Apps/MirsaTrExtra.swift", ROOT / "ios-app/Apps/MirsaTrForge.swift"]


def diagnostics_sources(directory):
    """Compile the pre-install diagnostics XCTest against its two production files.

    PreInstallDiagnostics.swift is pure Foundation and IPASHA256.swift needs only
    CryptoKit; the test's `@testable import Mirsa` is stripped so it runs without
    an app host, matching the German suite.
    """
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    tests = DIAGNOSTICS_TESTS.read_text().replace("@testable import Mirsa\n", "", 1)
    if "@testable import Mirsa" in tests:
        raise RuntimeError("PreInstallDiagnosticsTests import could not be stripped")
    (directory / "PreInstallDiagnosticsTests.swift").write_text(tests)
    return [DIAGNOSTICS_CORE, DIAGNOSTICS_SHA,
            directory / "PreInstallDiagnosticsTests.swift"]

def verify_sources(directory):
    """Compile the bulk-renew verification XCTest against its two Foundation-only
    production files. The test's `@testable import Mirsa` is stripped and the
    app's tr5 helper (ForgePortScan.swift, which drags in app dependencies) is
    replaced by a minimal English shim so the verdict code runs hostless."""
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    tests = VERIFY_TESTS.read_text().replace("@testable import Mirsa\n", "", 1)
    if "@testable import Mirsa" in tests:
        raise RuntimeError("ExpiryVerificationTests import could not be stripped")
    (directory / "ExpiryVerificationTests.swift").write_text(tests)
    shim = directory / "VerifyLocalizationShim.swift"
    shim.write_text(
        "import Foundation\n\n"
        "// Minimal stand-in for the app's tr5 (ios-app/Apps/ForgePortScan.swift) so the\n"
        "// hostless suite compiles the production verdict text without the app.\n"
        "func tr5(_ en: String, _ ar: String, de: String, ckb: String, kmr: String) -> String { en }\n")
    return [*VERIFY_MODELS, shim, directory / "ExpiryVerificationTests.swift"]


def theme_sources(directory):
    """Extract the production theme pieces FiveNewThemesTests compiles against.

    MirsaFiveThemes.swift is compiled as-is. Its SwiftUI/UIKit dependencies that live in
    larger app files (enum MirsaTheme, the five-language SourcesText helper, the backdrop
    anchor and Color(skinHex:)) are lifted verbatim so the test checks the real token table.
    """
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    style = (ROOT / "ios-app/Apps/MirsaStyle.swift").read_text()
    skins = (ROOT / "ios-app/Apps/MirsaSkins.swift").read_text()
    sources = (ROOT / "ios-app/Apps/SourcesTheme.swift").read_text()
    theme_start = style.index("enum MirsaTheme: String, CaseIterable, Identifiable {")
    theme_end = style.index("\n}\n", style.index("static var isLiquid: Bool { current == .liquid }", theme_start)) + 3
    theme_enum = style[theme_start:theme_end]
    key_start = style.index("private struct MirsaBackdropFrameKey: EnvironmentKey {")
    key_end = style.index("/// False inside a retained but hidden tab", key_start)
    backdrop_key = style[key_start:key_end]
    anchor_start = style.index("struct MirsaScreenAnchored<Content: View>: View {")
    anchor_end = style.index("\n// MARK: - Floating glass tab bar", anchor_start)
    anchor = style[anchor_start:anchor_end]
    color_start = skins.index("extension Color {\n    init(skinHex hex: UInt32, opacity: Double = 1) {")
    color_end = skins.index("\n}\n", skins.index("extension Color {", color_start)) + 3
    color_init = skins[color_start:color_end]
    flags_start = skins.index("extension MirsaTheme {\n    /// Full-app skins")
    flags_end = skins.index("\n/// Raw palette values from the approved mockups", flags_start)
    theme_flags = skins[flags_start:flags_end]
    src_start = sources.index("enum SourcesText {")
    src_end = sources.index("\n// MARK: - Theme for the Sources", src_start)
    sources_text = sources[src_start:src_end]
    (directory / "MirsaThemePortable.swift").write_text(
        "import SwiftUI\nimport UIKit\n\n" + theme_enum + "\n" + theme_flags + "\n" + backdrop_key + "\n"
        + anchor + "\n" + color_init + "\n" + sources_text + "\n")
    tests = THEME_TESTS.read_text().replace("@testable import Mirsa\n", "", 1)
    if "@testable import Mirsa" in tests:
        raise RuntimeError("FiveNewThemesTests import could not be stripped")
    (directory / "FiveNewThemesTests.swift").write_text(tests)
    return [directory / "MirsaThemePortable.swift", THEME_MODEL, directory / "FiveNewThemesTests.swift"]


def all_sources(directory):
    directory = Path(directory)
    sources = model_sources() + german_sources(directory / "portable")
    if diagnostics_available():
        sources += diagnostics_sources(directory / "portable")
    if verify_available():
        sources += verify_sources(directory / "portable-verify")
    if theme_available():
        sources += theme_sources(directory / "portable")
    return sources


def simulator(inventory):
    """Select an installed, available iPhone on the newest available iOS runtime."""
    runtimes = {r["identifier"]: r for r in inventory["runtimes"]
                if r.get("isAvailable") is True and
                r["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-")}
    candidates = []
    for runtime, devices in inventory["devices"].items():
        if runtime not in runtimes:
            continue
        version = tuple(int(v) for v in runtimes[runtime]["version"].split("."))
        for device in devices:
            if device.get("isAvailable") is True and device["name"].startswith("iPhone"):
                candidates.append((version, device.get("state") == "Booted",
                                   device["name"], device["udid"], runtime, device))
    if not candidates:
        raise RuntimeError("No available installed iPhone/iOS Simulator. Install a runtime; tests cannot be skipped.")
    chosen = max(candidates)
    return {**chosen[-1], "runtime": chosen[-2]}


def project_spec(directory):
    # Compile the exact production model and complete existing XCTest source.
    # No app host, app dependencies, generated fixtures or device SDK needed.
    sources = all_sources(directory)
    return {
        "name": "MirsaMultitask",
        "settings": {"base": {"SWIFT_VERSION": "5.0", "CODE_SIGNING_ALLOWED": "NO"}},
        "targets": {TARGET: {
            "type": "bundle.unit-test", "platform": "iOS", "deploymentTarget": "18.0",
            "sources": [{"path": str(source)} for source in sources],
            "settings": {"base": {
                "PRODUCT_BUNDLE_IDENTIFIER": "com.alaa.mirsa.multitask-tests",
                "GENERATE_INFOPLIST_FILE": "YES", "TEST_HOST": "", "BUNDLE_LOADER": "",
            }},
        }},
        "schemes": {TARGET: {
            "build": {"targets": {TARGET: ["test"]}},
            "test": {"config": "Debug", "targets": [TARGET]},
        }},
    }


def verify_summary(summary, expected):
    wanted = {"totalTestCount": expected, "passedTests": expected,
              "failedTests": 0, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or any(summary.get(k) != v for k, v in wanted.items()):
        raise RuntimeError(f"All {expected} XCTest cases must pass, none skipped: {summary}")
    return wanted


def logged(command, directory, name, env):
    print("+ " + " ".join(map(str, command)), flush=True)
    with (directory / name).open("w") as log:
        process = subprocess.Popen(command, cwd=ROOT, env=env, text=True,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        with process.stdout:
            for line in process.stdout:
                print(line, end="", flush=True)
                log.write(line)
                log.flush()
        status = process.wait()
    if status:
        raise subprocess.CalledProcessError(status, command)


def run_simulator(names):
    base = ROOT / "build/xctest-multitask"
    base.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="run-", dir=base))
    print(f"XCTest logs, inventory and result bundle retained at {directory}", flush=True)
    # Prevent inherited device SDK/deployment settings contaminating test tools.
    env = os.environ.copy()
    for key in ("SDKROOT", "IPHONEOS_DEPLOYMENT_TARGET", "MACOSX_DEPLOYMENT_TARGET",
                "SWIFT_EXEC", "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC"):
        env.pop(key, None)
    inventory = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "--json"], env=env, text=True))
    (directory / "simulators.json").write_text(json.dumps(inventory, indent=2) + "\n")
    device = simulator(inventory)
    (directory / "selection.json").write_text(
        json.dumps({"device": device, "expectedTests": names}, indent=2) + "\n")
    print(f"Running ALL {len(names)} XCTest cases on {device['name']} ({device['runtime']}, {device['udid']})", flush=True)
    spec = directory / "project.json"
    spec.write_text(json.dumps(project_spec(directory), indent=2) + "\n")
    logged(["xcodegen", "generate", "--spec", str(spec), "--project", str(directory)],
           directory, "xcodegen.log", env)
    if device["state"] != "Booted":
        logged(["xcrun", "simctl", "boot", device["udid"]], directory, "boot.log", env)
    logged(["xcrun", "simctl", "bootstatus", device["udid"], "-b"],
           directory, "bootstatus.log", env)
    result = directory / "Tests.xcresult"
    logged(["xcodebuild", "test",
            "-project", str(directory / "MirsaMultitask.xcodeproj"),
            "-scheme", TARGET, "-configuration", "Debug", "-sdk", "iphonesimulator",
            "-destination", f"platform=iOS Simulator,id={device['udid']}",
            "-destination-timeout", "180", "-derivedDataPath", str(directory / "DerivedData"),
            "-resultBundlePath", str(result), "-parallel-testing-enabled", "NO",
            "-test-timeouts-enabled", "YES", "-maximum-test-execution-time-allowance", "120",
            "CODE_SIGNING_ALLOWED=NO"],
           directory, "xcodebuild.log", env)
    summary = json.loads(subprocess.check_output(
        ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)],
        env=env, text=True))
    (directory / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    counts = verify_summary(summary, len(names))
    print("Simulator XCTest verified: " + json.dumps(counts, sort_keys=True), flush=True)


def run_portable(names):
    with tempfile.TemporaryDirectory(prefix="mirsa-multitask-") as temp:
        directory = Path(temp)
        sources = all_sources(directory)
        registrations = ",\n".join(f'("{name}", {cls}.{name})' for cls, name in test_inventory())
        main = directory / "main.swift"
        main.write_text("import XCTest\nXCTMain([testCase([\n" + registrations + "\n])])\n")
        executable = directory / "tests"
        extra = os.environ.get("SWIFTC_FLAGS", "").split()
        subprocess.run([os.environ.get("SWIFTC", "swiftc"), *extra, *map(str, sources),
                        str(main), "-o", str(executable)], cwd=ROOT, check=True)
        print(f"Portable XCTest: all {len(names)} multitask/motion/search/german cases compiled and run", flush=True)
        subprocess.run([str(executable)], cwd=ROOT, check=True)


if __name__ == "__main__":
    names = [name for _, name in test_inventory()]
    if platform.system() == "Darwin":
        run_simulator(names)
    else:
        run_portable(names)
