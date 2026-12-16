#!/usr/bin/env python3
"""Verify self-renew trusted ownership lifecycle, guest-HOME durability, UI menu cleanup,
manual/renew shared staged pipeline, and all-target Beegram provenance/inventory.
"""
import argparse
import json
import os
import pathlib
import platform
import shutil
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--report", type=pathlib.Path)
    args = parser.parse_args()

    apps_view = (ROOT / "ios-app/Apps/AppsView.swift").read_text()
    apps_store = (ROOT / "ios-app/Apps/AppsStore.swift").read_text()
    guest_loader = (ROOT / "ios-app/Apps/GuestLoader.m").read_text()
    ownership_h = (ROOT / "ios-app/Apps/MirsaInstallOwnership.h").read_text()
    host_roots_h = (ROOT / "ios-app/Apps/MirsaHostRoots.h").read_text()
    rust_ws = (ROOT / "rust-core/src/install_workspace.rs").read_text()

    # 1. Verify UI cleanup: temporary Notes entries & dropped IG data repair removed, normal items preserved.
    for removed in [
        "Notes metadata probe (next launch only)",
        "Share Notes probe report",
        "Review Notes quarantine",
        "Repair Instagram storage",
        "mirsa.notesProbe.nextGuestID",
        "igQuarantineApp55",
        "igStorageRepairApp56",
    ]:
        assert removed not in apps_view, f"Removed UI symbol/string still present: {removed}"
    for kept in [
        'L.t("menu.open")',
        'L.t("menu.toReal")',
        'L.t("menu.resign")',
        'tr("Export file list"',
        'tr("Export guest diagnostics"',
        'tr("Data backups"',
        'tr("Add to Home Screen"',
        'L.t("menu.info")',
        'GuestProvenanceDiagnostic.export(targets: selectedTargets)',
    ]:
        assert kept in apps_view, f"Expected context menu item missing: {kept}"

    # 2. Verify persisted Notes probe flag disarmed cleanly on startup and guest launch without wiping prefs/data.
    assert 'ud.removeObject(forKey: "mirsa.notesProbe.nextGuestID")' in apps_store
    assert 'BOOL notesProbe = NO;' in guest_loader
    assert '[d removeObjectForKey:@"mirsa.notesProbe.nextGuestID"]' in guest_loader

    # 3. Verify manual/renew/launch share staged container resign pipeline + journal swap (no blind in-place mutation).
    assert "private func performStagedContainerResign(" in apps_store
    resign_fn = apps_store[apps_store.index("func resign("):apps_store.index("// MARK: Real apps")]
    cert_fn = apps_store[apps_store.index("func resignContainerIfCertChanged("):apps_store.index("func resign(")]
    assert "SideloadService.containerSign(appDir:" not in resign_fn
    assert "SideloadService.containerSign(appDir:" not in cert_fn
    assert "performStagedContainerResign" in resign_fn and "performStagedContainerResign" in cert_fn

    # 4. Verify actionable ownership diagnostics wired cleanly.
    assert "MirsaInstallOwnedLastError" in ownership_h and "MirsaHostRootsLastError" in host_roots_h
    assert "MirsaInstallOwnedLastError" in apps_store and "MirsaInstallOwnedLastError" in rust_ws

    # 5. Compile & execute native C self-renew ownership fixture (normal, HOME mutated, 0755 repair, 0777 reject, Library fallback).
    with tempfile.TemporaryDirectory(prefix="mi-own56-") as td:
        tmp = pathlib.Path(td)
        host = tmp / "host-container"
        host.mkdir(mode=0o700)
        exe = tmp / "ownership56"
        cc = "clang"
        flags = ["-std=c11", "-Wall", "-Wextra", "-Werror", "-fsanitize=address,undefined"]
        if platform.system() != "Darwin":
            flags += ["-D_GNU_SOURCE"]
        else:
            darwin_sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
            cc = subprocess.check_output(["xcrun", "--sdk", "macosx", "--find", "clang"], text=True).strip()
            flags += ["-isysroot", darwin_sdk]
        subprocess.run(
            [cc, *flags, str(ROOT / "tests/MirsaInstallOwnership56Tests.c"), "-o", str(exe)],
            check=True, timeout=60
        )
        subprocess.run([str(exe), str(host)], check=True, timeout=30)

        # 6. Also run SwiftUI/Foundation checks on Darwin for GuestProvenanceDiagnostic & FileInventory all-target Beegram support.
        if platform.system() == "Darwin":
            swiftc = subprocess.check_output(["xcrun", "--sdk", "macosx", "--find", "swiftc"], text=True).strip()
            sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
            sdkflags = ["-sdk", sdk, "-target", "x86_64-apple-macosx13.0", "-swift-version", "5"]

            # Test GuestProvenanceDiagnostic all-target Beegram discovery with empty GuestArchiveProvenance stub
            diag_src = (ROOT / "ios-app/Apps/GuestProvenanceDiagnostic.swift").read_text()
            stub_archive = """
enum GuestArchiveProvenance {
    static func collect(applicationSupport: URL, documents: URL, temporary: URL,
                        archiveURLs: [URL] = [], trustedHome: URL? = nil,
                        targets: Set<String> = []) -> [String: Any] {
        ["targetsCount": targets.count, "hasBeegram": targets.contains("com.beegram.app")]
    }
}
"""
            driver = """
@main struct DiagAllTargets {
    static func main() throws {
        let fm = FileManager.default
        var template = Array((NSHomeDirectory() + "/.mirsa-diag56-XXXXXX").utf8CString)
        guard let created = mkdtemp(&template) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let root = URL(fileURLWithPath: String(cString: created), isDirectory: true)
        let docs = root.appendingPathComponent("docs")
        let air = root.appendingPathComponent("air")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        try fm.createDirectory(at: air.appendingPathComponent("Container/Applications/com.beegram.app.app"), withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.beegram.app", "CFBundleExecutable": "Beegram"],
            format: .xml, options: 0
        )
        try plist.write(to: air.appendingPathComponent("Container/Applications/com.beegram.app.app/Info.plist"))
        try Data("bin".utf8).write(to: air.appendingPathComponent("Container/Applications/com.beegram.app.app/Beegram"))
        defer { try? fm.removeItem(at: root) }
        let url = try GuestProvenanceDiagnostic.export(root: air, documents: docs, trustedHome: root, targets: ["com.beegram.app"])
        let txt = try String(contentsOf: url, encoding: .utf8)
        precondition(txt.contains("com.beegram.app"))
        precondition(txt.contains("\\"hasBeegram\\" : true"))
        print("PASS GuestProvenanceDiagnostic exports Beegram and all installed container targets dynamically")
    }
}
"""
            d_swift = tmp / "DiagAllTargets.swift"
            d_swift.write_text(diag_src + "\n" + stub_archive + "\n" + driver)
            d_bin = tmp / "diag-alltargets"
            subprocess.run([swiftc, *sdkflags, "-parse-as-library", str(d_swift), "-o", str(d_bin)], check=True, timeout=90)
            subprocess.run([str(d_bin)], check=True, timeout=20)

            subprocess.run(
                [swiftc, *sdkflags, "-typecheck", "-D", "MIRSA_INVENTORY55_TESTING",
                 str(ROOT / "ios-app/Apps/MirsaGuestFileInventory55.swift"),
                 str(ROOT / "tests/MirsaGuestFileInventory55Tests.swift")],
                check=True, timeout=90
            )
            anchor_c = tmp / "inv56_anchor.c"
            anchor_c.write_text(
                f'#include "{ROOT / "ios-app/Apps/MirsaHostRoots.h"}"\n'
                'void TestCaptureHost(const char *path) { MirsaHostRootsCapture(path, path); }\n'
            )
            anchor_o = tmp / "inv56_anchor.o"
            subprocess.run(
                [cc, "-std=c11", "-Wall", "-Wextra", "-Werror", "-target", "x86_64-apple-macosx13.0",
                 "-isysroot", sdk, "-c", str(anchor_c), "-o", str(anchor_o)],
                check=True, timeout=60
            )
            inv_driver = tmp / "InventoryAllTargets.swift"
            inv_driver.write_text("""
import Foundation
import Darwin
@_silgen_name("TestCaptureHost") private func TestCaptureHost(_ path: UnsafePointer<CChar>)
@main struct InventoryAllTargets {
    static func main() throws {
        let fm = FileManager.default
        var template = Array((NSHomeDirectory() + "/.mirsa-inv56-XXXXXX").utf8CString)
        guard let created = mkdtemp(&template) else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let home = URL(fileURLWithPath: String(cString: created), isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Library/Caches"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        let appDir = home.appendingPathComponent("Library/Application Support/AirCardApps/Container/Applications/com.beegram.app.app")
        let beeData = home.appendingPathComponent("Library/Application Support/AirCardApps/Container/Data/com.beegram.app")
        let noAppData = home.appendingPathComponent("Library/Application Support/AirCardApps/Container/Data/com.noapp.guest")
        try fm.createDirectory(at: appDir.appendingPathComponent("Frameworks"), withIntermediateDirectories: true)
        try fm.createDirectory(at: beeData, withIntermediateDirectories: true)
        try fm.createDirectory(at: noAppData, withIntermediateDirectories: true)
        try Data("bin".utf8).write(to: appDir.appendingPathComponent("Beegram"))
        try Data("tweak".utf8).write(to: appDir.appendingPathComponent("Frameworks/CustomTweak.dylib"))
        home.path.withCString { TestCaptureHost($0) }
        let beeURL = try MirsaGuestFileInventory55.export(bundleID: "com.beegram.app", guestRoot: beeData)
        let beeText = try String(contentsOf: beeURL, encoding: .utf8)
        let beePaths = beeText.split(separator: "\\n").compactMap { line -> String? in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
            return obj["path"] as? String
        }
        precondition(beePaths.contains("Library/Application Support/AirCardApps/Container/Applications/com.beegram.app.app/Beegram"))
        precondition(beePaths.contains("Library/Application Support/AirCardApps/Container/Applications/com.beegram.app.app/Frameworks/CustomTweak.dylib"))
        let noAppURL = try MirsaGuestFileInventory55.export(bundleID: "com.noapp.guest", guestRoot: noAppData)
        let noAppText = try String(contentsOf: noAppURL, encoding: .utf8)
        let noAppRecords = noAppText.split(separator: "\\n").compactMap { line -> String? in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
            return obj["record"] as? String
        }
        precondition(!noAppRecords.contains("error"))
        print("PASS MirsaGuestFileInventory55 Darwin real host-anchor Beegram app+data inventory + missing .app skip")
    }
}
""")
            inv_bin = tmp / "inventory56"
            subprocess.run(
                [swiftc, *sdkflags, "-parse-as-library",
                 str(ROOT / "ios-app/Apps/MirsaGuestFileInventory55.swift"),
                 str(inv_driver), str(anchor_o), "-o", str(inv_bin)],
                check=True, timeout=90
            )
            subprocess.run([str(inv_bin)], check=True, timeout=30)

    report = {
        "platform": platform.system(),
        "uiCleanupVerified": True,
        "notesProbeDisarmed": True,
        "sharedStagedResignVerified": True,
        "ownershipCTestsPassed": True,
    }
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
