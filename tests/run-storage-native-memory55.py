#!/usr/bin/env python3
"""Darwin-only native CryptoKit/Foundation RSS gate. No CI dispatch.
Usage on macOS: python3 tests/run-storage-native-memory55.py --report /tmp/storage-memory55.json
Linux syntax preflight ONLY: SWIFTC=/path/to/swiftc python3 ... --preflight
Extracts production synchronous scan methods VERBATIM into the same private scope.
Only fixture roots/category/UI item shell replace app dependencies. ScanIO is compiled
unchanged. No fake SHA256, CryptoKit substitution or Linux memory result is accepted.
"""
import argparse
import hashlib
import json
import os
import platform
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
VIEW = "ios-app/Apps/MirsaStorageView.swift"
IO = "ios-app/Apps/MirsaStorageScanIO.swift"
FIXTURE = ROOT / "tests/MirsaStorageNativeMemory55.swift"
CASES = ["sparse-temp", "real-hash", "retained-rows", "long-path-rows", "metadata-cap", "near-cap-metadata"]


def generated_scanner(source):
    # Keep the complete private labels/metadata/category/filesystem methods byte-for-byte.
    start = source.index("    /// Localized suffixes, resolved on the MainActor")
    end = source.index("    // MARK: In-use guard")
    methods = source[start:end]
    item = source[source.index("struct MirsaStorageItem:"):source.index("/// Opaque solid card")]
    constants_start = source.index("    /// Files counted under Translations")
    constants_end = source.index("    // MARK: Scan (background", constants_start)
    constants = source[constants_start:constants_end]
    prefix = """import Foundation
import CryptoKit
// The only UI shell: category has the production cases, without colors/SwiftUI.
enum MirsaStorageCategory: String, CaseIterable { case projects, signed, originals, tweaks, cache, translations, certificates }
enum MirsaManagedTmp {
    static let root = NativeFixture.root.appendingPathComponent("managed-tmp")
}
enum NativeScanner {
    // Inject fixture-only roots. No production method bodies are rewritten.
    private nonisolated static let appSupport = NativeFixture.root.appendingPathComponent("ApplicationSupport")
    private nonisolated static let documents = NativeFixture.root.appendingPathComponent("Documents")
    private nonisolated static let caches = NativeFixture.root.appendingPathComponent("Caches")
    private nonisolated static let signedExportsRoot = appSupport.appendingPathComponent("MirsaSignedExports")
    private nonisolated static let airCardRoot = appSupport.appendingPathComponent("AirCardApps")
    private nonisolated static let tweakLibraryRoot = appSupport.appendingPathComponent("MirsaTweakLibrary")
    private nonisolated static let personalAppsRoot = appSupport.appendingPathComponent("MirsaPersonalApps")
    private nonisolated static let projectsRoot = documents.appendingPathComponent("Projects")
"""
    wrapper = """
    // Test entry points only, inside the original private method scope.
    static func signedRows() throws -> [MirsaStorageItem] { try scanSigned() }
    static func originalRows() throws -> [MirsaStorageItem] { try scanOriginals(libraryApps: []) }
    static func cacheRows() throws -> [MirsaStorageItem] { try scanCache() }
    static func completeScan() throws -> [MirsaStorageCategory: [MirsaStorageItem]] {
        let metadata = try loadScanMetadata()
        let labels = ScanLabels(icon: "Icon", settings: "Settings", installedApp: "Installed",
                                appData: "Data", appIcons: "Icons", files: "files")
        var retained: [MirsaStorageCategory: [MirsaStorageItem]] = [:]
        for category in MirsaStorageCategory.allCases {
            retained[category] = try scanCategory(category, libraryApps: metadata.apps,
                                                tweakItems: metadata.tweaks, labels: labels)
        }
        return retained
    }
}
"""
    return "import Foundation\n" + item + prefix + constants + methods + wrapper, methods


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--preflight", action="store_true", help="syntax only; NEVER satisfies the native gate")
    parser.add_argument("--production-ref", required=True, help="external exact final production source commit, required")
    parser.add_argument("--report", type=Path)
    parser.add_argument("--compare-production-ref", help="optional independent app build source; must match when supplied")
    args = parser.parse_args()
    revision = subprocess.check_output(["git", "rev-parse", args.production_ref], cwd=ROOT, text=True).strip()
    hashes = {}
    blob_ids = {}
    comparison_revision = (subprocess.check_output(["git", "rev-parse", args.compare_production_ref], cwd=ROOT, text=True).strip() if args.compare_production_ref else None)
    for path in [VIEW, IO]:
        data = (ROOT / path).read_bytes()
        committed = subprocess.check_output(["git", "show", revision + ":" + path], cwd=ROOT)
        if data != committed:
            raise SystemExit("FAIL uncommitted/mismatched production source: " + path)
        hashes[path] = hashlib.sha256(data).hexdigest()
        blob_ids[path] = subprocess.check_output(["git", "rev-parse", revision + ":" + path], cwd=ROOT, text=True).strip()
        comparison_blob = (subprocess.check_output(["git", "rev-parse", comparison_revision + ":" + path], cwd=ROOT, text=True).strip() if comparison_revision else None)
        if comparison_revision and comparison_blob != blob_ids[path]:
            raise SystemExit("FAIL scanner differs from existing app build: " + path)
    extracted, methods = generated_scanner((ROOT / VIEW).read_text())
    # Assert original source block inclusion, not a fake digest/scanner implementation.
    assert methods in extracted and "struct SHA256" not in extracted
    assert "import CryptoKit" in extracted and "hash.update(data: $0)" in methods
    compiler = os.environ.get("SWIFTC") or shutil.which("swiftc")
    if not compiler:
        raise SystemExit("Swift compiler unavailable")
    report = {
        "production_ref": revision, "production_sha256": hashes, "production_git_blobs": blob_ids,
        "comparison_production_ref": comparison_revision, "comparison_blobs_identical": True if comparison_revision else None,
        "extraction_transform": "MirsaStorageItem verbatim; constants verbatim; entire block from Localized suffixes through before In-use guard verbatim, including scanSigned/signedDigest/resourceValues/String(format:); roots only injected; category UI replaced with production cases; test wrappers added in same private scope",
        "extracted_methods_sha256": hashlib.sha256(methods.encode()).hexdigest(),
        "fixture_sha256": hashlib.sha256(FIXTURE.read_bytes()).hexdigest(),
        "runner_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
        "platform": platform.platform(), "native_gate_passed": False,
        "scope": "production synchronous scanners + unchanged ScanIO; real Darwin Foundation/CryptoKit; fixture roots/category shell only; excludes SwiftUI/MainActor publication and iPhone validation",
        "limit_bytes": 256 * 1024 * 1024, "cases": [],
    }
    if not args.preflight and platform.system() != "Darwin":
        raise SystemExit("FAIL Darwin/macOS is mandatory. --preflight checks syntax only, not this gate.")
    with tempfile.TemporaryDirectory(prefix="mirsa-native-memory-build-") as temp:
        generated = Path(temp) / "NativeScanner.swift"
        generated.write_text(extracted)
        sources = [str(ROOT / IO), str(generated), str(FIXTURE)]
        subprocess.run([compiler, "-parse", *sources], check=True)
        if args.preflight:
            print("PASS syntax/extraction preflight ONLY; no native compilation/RSS/crypto execution")
        else:
            binary = str(Path(temp) / "storage-native-memory55")
            sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
            compiler = subprocess.check_output(["xcrun", "--sdk", "macosx", "--find", "swiftc"], text=True).strip()
            sdkflags = ["-sdk", sdk, "-target", "x86_64-apple-macosx13.0"]
            pre = Path(temp) / "preflight.swift"
            pre.write_text('import Foundation\nimport CryptoKit\nprint(ProcessInfo.processInfo.operatingSystemVersionString)\nprint(SHA256.hash(data: Data("native".utf8)))\n')
            subprocess.run([compiler, *sdkflags, str(pre), "-o", str(Path(temp) / "preflight")], check=True)
            report["sdk_preflight"] = subprocess.check_output([str(Path(temp) / "preflight")], text=True)
            report["sdk"] = sdk
            flags = [*sdkflags, "-O", "-swift-version", "5", "-parse-as-library"]
            subprocess.run([compiler, *flags, *sources, "-o", binary], check=True)
            report["compiler"] = subprocess.check_output([compiler, "--version"], text=True).strip()
            report["compiler_flags"] = flags
            failures = []
            for case in CASES:
                # Each process has an independent Darwin ru_maxrss high-water mark.
                started = time.monotonic()
                try:
                    run = subprocess.run([binary, case], text=True, capture_output=True, timeout=600)
                    print(run.stdout, end="")
                    if run.stderr:
                        print(run.stderr, end="")
                    rows = [json.loads(line) for line in run.stdout.splitlines() if line.startswith("{")]
                    if len(rows) != 1:
                        result = {"case": case, "passed": False, "error": "missing unique result JSON", "returncode": run.returncode}
                    else:
                        result = rows[0]
                        result["returncode"] = run.returncode
                        result["native_path_preflight"] = run.stderr
                    if run.returncode != 0 or result.get("peak_rss_bytes", -1) <= 0 or result.get("peak_rss_bytes", 0) > report["limit_bytes"]:
                        result["passed"] = False
                except subprocess.TimeoutExpired:
                    result = {"case": case, "passed": False, "error": "600 second process timeout"}
                result["elapsed_seconds"] = time.monotonic() - started
                report["cases"].append(result)
                if result.get("passed") is not True:
                    failures.append(case)
                if args.report:
                    args.report.write_text(json.dumps(report, indent=2) + "\n")
            report["native_gate_passed"] = not failures and len(report["cases"]) == len(CASES)
            report["failed_cases"] = failures
    if args.report:
        args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, sort_keys=True))
    if not args.preflight and not report["native_gate_passed"]:
        raise SystemExit("FAIL native memory gate: " + ", ".join(report.get("failed_cases", [])))


if __name__ == "__main__":
    main()
