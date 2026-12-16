#!/usr/bin/env python3
"""Verify self-renew trusted ownership lifecycle, guest-HOME durability, UI menu cleanup,
manual/renew shared staged pipeline, and all-target Beegram provenance/inventory.
"""
import argparse
import hashlib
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

    # 4b. Verify TikDog/embedded tweak detection, injection-style reloading/reasons, and extracted-app UIActivityViewController share wiring.
    ipa_svc = (ROOT / "ios-app/Apps/IPAEditorService.swift").read_text()
    perf_src = (ROOT / "ios-app/Apps/PersonalProjectPerformance.swift").read_text()
    editor_src = (ROOT / "ios-app/Apps/IPAEditorView.swift").read_text()
    detail_src = (ROOT / "ios-app/Apps/PersonalProjectDetailView.swift").read_text()
    addon_src = (ROOT / "ios-app/Apps/AddonRows.swift").read_text()
    folder_src = (ROOT / "ios-app/Apps/PersonalProjectFolder.swift").read_text()
    browser_src = (ROOT / "ios-app/Apps/BundleFileBrowserView.swift").read_text()
    assert "static func detectedEmbeddedTweaks(" in ipa_svc
    assert "detectedEmbeddedTweaks(in: app)" in perf_src and "detectedEmbeddedTweaks(in: baseline)" in editor_src
    assert "var disabledReason: String? = nil" in addon_src and "let reason = o.disabledReason" in addon_src
    assert "injectionCaps.methodState(" in detail_src
    assert "let missingComponent = comps.contains { injectionCaps.component($0.id) == nil }" in detail_src
    assert "targetDiscovery.whenLeaseAvailable" in detail_src
    assert "UIActivityViewController(activityItems: validated" in folder_src
    assert "popoverPresentationController" in folder_src and "topPresentingViewController" in folder_src
    assert "MirsaShareValidation.validateFileURLs" in folder_src
    assert "MirsaSharePresenter.present(" in folder_src and "MirsaSharePresenter.present(" in browser_src
    assert "ShareLink(" not in browser_src, "ShareLink silently fails in BundleFileBrowserView contextMenu/toolbar"

    # 4c. Verify v2 addon binary pins and human-confirmed collision wiring across signing/editor flows.
    insp_bin = ROOT / "ios-app/InspectorAssets/MirsaInspector.dylib"
    live_bin = ROOT / "ios-app/LiveEditAssets/MirsaLiveEdit.dylib"
    assert hashlib.sha256(insp_bin.read_bytes()).hexdigest() == "4a257e6cb32d841905c6b96a323bea4eef9ec85892b310bd863fd0397697b751"
    assert hashlib.sha256(live_bin.read_bytes()).hexdigest() == "c03e77fb624f44ccc1c08dc78a5ff030926225922acd6ec0e9325fedb1f951ca"
    proof_json = json.loads((ROOT / "live-edit/build-proof.json").read_text())
    assert proof_json["files"]["ios-app/LiveEditAssets/MirsaLiveEdit.dylib"] == "c03e77fb624f44ccc1c08dc78a5ff030926225922acd6ec0e9325fedb1f951ca"
    assert "InjectionCollisionPlan.preflightCollisions(" in detail_src
    assert "InjectionCollisionPlan.replaceButtonTitle()" in detail_src
    assert "InjectionCollisionPlan.preflightCollisions(" in editor_src
    assert "InjectionCollisionPlan.replaceButtonTitle()" in editor_src
    cert_src = (ROOT / "ios-app/Apps/PersonalCertificateView.swift").read_text()
    live_src = (ROOT / "ios-app/Apps/LiveEditSigning.swift").read_text()
    addons_src = (ROOT / "ios-app/Apps/SigningAddons.swift").read_text()
    assert "replaceCollisions: options.shouldReplaceCollisions" in cert_src
    assert "LiveEditSigning.$activeOptions.withValue(options)" in cert_src
    assert "activeOptions?.hasExplicitAddon(named: library)" in live_src
    assert "options.hasExplicitAddon(named: library)" in addons_src
    assert "SigningCollisionError(names:" in live_src and "SigningCollisionError(names:" in addons_src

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

            # 7. Run embedded tweak grouping + TikDog/BHTikTokPlus5 checks on Darwin swiftc.
            subprocess.run(
                ["python3", str(ROOT / "scripts/tests/embedded_tweak_plan_test.py")],
                env={**os.environ, "SWIFTC": swiftc, "SDKROOT": sdk, "SWIFTC_SDK": sdk}, check=True, timeout=90
            )

            # 7b. Verify ObjC entry point main.m + GuestLoader.m syntax on iphoneos SDK before Xcode build.
            iphone_sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
            iphone_cc = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--find", "clang"], text=True).strip()
            subprocess.run(
                [iphone_cc, "-fobjc-arc", "-fmodules", "-fsyntax-only", "-target", "arm64-apple-ios18.0",
                 "-isysroot", iphone_sdk, "-Werror=implicit-function-declaration",
                 str(ROOT / "ios-app/Apps/main.m"), str(ROOT / "ios-app/Apps/GuestLoader.m")],
                check=True, timeout=60
            )

            # 8. Compile & execute MirsaShareValidation & InjectionCapabilities methodState tests on Darwin.
            im_src = (ROOT / "ios-app/Apps/InjectionMethod.swift").read_text()
            im_core = im_src[im_src.index("enum InjectionMethod:"):im_src.index("struct OriginalPluginReplacement:")]
            val_start = folder_src.index("enum MirsaShareValidation {")
            val_end = folder_src.index("#if canImport(UIKit)", val_start)
            val_core = folder_src[val_start:val_end]
            share_driver = tmp / "ShareAndStyle56.swift"
            share_driver.write_text('''
import Foundation

func personalText(_ en: String, _ ar: String) -> String { en }
func tr(_ en: String, _ ar: String, ckb: String, kmr: String) -> String { en }
func tr5(_ en: String, _ ar: String, de: String, ckb: String, kmr: String) -> String { en }

enum MirsaShareError: LocalizedError, Equatable {
    case emptySelection
    case notFileURL(String)
    case missingOrNotRegular(String)
    case unreadableFile(String)
    case unavailablePresenter
    var errorDescription: String? {
        switch self {
        case .emptySelection: return personalText("No shareable file is selected.", "")
        case .notFileURL(let n): return n
        case .missingOrNotRegular(let n): return n
        case .unreadableFile(let n): return n
        case .unavailablePresenter: return "unavailable"
        }
    }
}
''' + "\n" + val_core + "\n" + im_core + '''
@main struct ShareAndStyle56Tests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mirsa56-share-style-\\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let dylib = root.appendingPathComponent("tikdog.dylib")
        let bytes = Data([0xcf, 0xfa, 0xed, 0xfe, 1, 2, 3, 4])
        try bytes.write(to: dylib)
        let ok = try MirsaShareValidation.validateFileURLs([dylib])
        precondition(ok == [dylib])
        let afterBytes = try Data(contentsOf: dylib)
        precondition(afterBytes == bytes, "Share validation must never modify source file")
        do { _ = try MirsaShareValidation.validateFileURLs([root]); fatalError("directory accepted") } catch MirsaShareError.missingOrNotRegular {}
        do { _ = try MirsaShareValidation.validateFileURLs([dylib], isReadable: { _ in false }); fatalError("unreadable accepted") } catch MirsaShareError.unreadableFile {}
        do { _ = try MirsaShareValidation.validateFileURLs([]); fatalError("empty accepted") } catch MirsaShareError.emptySelection {}

        let caps = InjectionCapabilities.parse(Data("""
        {"targets":[{"id":"App","kind":"main","label":"TikTok"},{"id":"PlugIns/S.appex/S","kind":"extension","label":"S"}],
         "methods":[{"id":"direct","enabled":true},{"id":"load_control","enabled":true}],
         "components":[{"id":"p1","methods":[{"id":"direct","enabled":true},{"id":"load_control","enabled":true},{"id":"shared_library","enabled":false,"reason":"shared_no_common_dependency"},{"id":"separate_extension","enabled":true}],
         "eligibleTargets":{"direct":["App"],"load_control":["App"],"separate_extension":["PlugIns/S.appex/S"]},"sharedCandidates":[]}]}
        """.utf8))!
        let directState = caps.methodState(.direct, component: "p1")
        precondition(directState.enabled && directState.disabledReason == nil)
        let sharedState = caps.methodState(.shared_library, component: "p1")
        precondition(!sharedState.enabled && sharedState.disabledReason == InjectionCapabilities.reasonText("shared_no_common_dependency"))
        let missingState = InjectionCapabilities().methodState(.direct, component: "pending", loading: true)
        precondition(!missingState.enabled && missingState.disabledReason != nil)
        print("PASS MirsaShareValidation + pending InjectionMethod state checks on Darwin")
    }
}
''')
            s_bin = tmp / "share-style56"
            subprocess.run([swiftc, *sdkflags, "-parse-as-library", str(share_driver), "-o", str(s_bin)], check=True, timeout=90)
            subprocess.run([str(s_bin)], check=True, timeout=20)

            # 9. Verify v2 collector integrity pins and human-confirmed collision + arbitration helpers on Darwin.
            subprocess.run(
                ["python3", str(ROOT / "scripts/test-collector-integrity42.py")],
                env={**os.environ, "SWIFTC": swiftc, **({"SDKROOT": sdk, "SWIFTC_SDK": sdk} if sdk else {})},
                check=True, timeout=90
            )
            plan_src = (ROOT / "ios-app/Apps/ExistingLibraryPlan.swift").read_text()
            opts_src = (ROOT / "ios-app/Apps/PersonalProjectOptions.swift").read_text()
            coll_slice = plan_src[plan_src.index("struct SigningCollisionError:"):]
            opts_slice = opts_src[opts_src.index("struct PersonalProjectOptions:"):opts_src.index("func personalText(")]
            col_driver = tmp / "CollisionPlan56.swift"
            col_driver.write_text('''
import Foundation

enum AppLanguage: String, CaseIterable {
    case english = "en", arabic = "ar", german = "de", kurmanji = "kmr", sorani = "ckb"
}
enum AppLanguageStore { static var snapshot: AppLanguage = .arabic }
struct ExistingLibraryEdit: Codable, Equatable, Sendable {
    var owner: String
    var removed: [String] = []
    var order: [String] = []
    var disabled: [String]? = nil
}
struct ExistingProjectLibrary: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let owner: String
    let loadPath: String
    let kind: String
    let bundledPath: String?
}
struct InjectionPlanEntry: Codable, Sendable {
    var id: String
    var library: String
    var replacement: String? = nil
}
enum ArabicTranslatePrefs { static func isOn(_ id: String) -> Bool { false } }
struct PersonalProjectDraft { var translateArabic: Bool? = nil }
enum BackgroundNotificationMethod: String, Codable, Sendable { case audio, significantLocation }
struct SigningSoundReplacement: Codable, Sendable {}
struct BundleOverlay: Codable, Sendable { var isEmpty: Bool { true } }
''' + "\n" + opts_slice + "\n" + coll_slice + '''
@main struct CollisionPlan56Tests {
    static func main() throws {
        let existing = [
            ExistingProjectLibrary(id: "1", owner: "App", loadPath: "@loader_path/Frameworks/MirsaLiveEdit.dylib", kind: "tweak", bundledPath: "Frameworks/MirsaLiveEdit.dylib"),
            ExistingProjectLibrary(id: "2", owner: "App", loadPath: "@rpath/Vendor.framework/Vendor", kind: "framework", bundledPath: "Frameworks/Vendor.framework/Vendor"),
        ]
        let hits = InjectionCollisionPlan.preflightCollisions(
            existingLibraries: existing,
            edits: [],
            explicitAddonURLs: [URL(fileURLWithPath: "/tmp/MirsaLiveEdit.dylib"), URL(fileURLWithPath: "/tmp/Fresh.dylib")],
            builtInNames: ["MirsaInspector.dylib", "MirsaLiveEdit.dylib"]
        )
        precondition(hits == ["MirsaLiveEdit.dylib"], "Unexpected preflight hits: \\(hits)")
        let afterRemove = InjectionCollisionPlan.preflightCollisions(
            existingLibraries: existing,
            edits: [ExistingLibraryEdit(owner: "App", removed: ["@loader_path/Frameworks/MirsaLiveEdit.dylib"])],
            explicitAddonURLs: [URL(fileURLWithPath: "/tmp/MirsaLiveEdit.dylib")],
            builtInNames: []
        )
        precondition(afterRemove.isEmpty, "Removed entry should not trigger preflight prompt")
        precondition(InjectionCollisionPlan.collidingNames(from: "MIRSA_COLLISION:MirsaLiveEdit.dylib") == ["MirsaLiveEdit.dylib"])
        precondition(InjectionCollisionPlan.collidingNames(from: "Frameworks filename collision: /var/mobile/Containers/Frameworks/MirsaLiveEdit.dylib") == ["MirsaLiveEdit.dylib"])
        precondition(InjectionCollisionPlan.collidingNames(from: "Existing target Frameworks filename collision") == [])
        precondition(InjectionCollisionPlan.collidingNames(from: "Some unrelated error") == nil)
        let arMsg = InjectionCollisionPlan.promptMessage(names: ["MirsaLiveEdit.dylib"], language: .arabic)
        precondition(arMsg == "«MirsaLiveEdit.dylib» موجود أصلاً بالتطبيق. استبدله بالجديد؟", "Unexpected AR message: \\(arMsg)")
        for lang in AppLanguage.allCases {
            let msg = InjectionCollisionPlan.promptMessage(names: ["MirsaLiveEdit.dylib"], language: lang)
            precondition(!msg.isEmpty && !msg.contains("/var/"))
            precondition(!InjectionCollisionPlan.replaceButtonTitle(language: lang).isEmpty)
            precondition(!InjectionCollisionPlan.cancelButtonTitle(language: lang).isEmpty)
        }
        var encodedMap = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(PersonalProjectOptions())) as! [String: Any]
        encodedMap.removeValue(forKey: "replaceCollisions")
        let legacyJSON = try JSONSerialization.data(withJSONObject: encodedMap)
        let decoded = try JSONDecoder().decode(PersonalProjectOptions.self, from: legacyJSON)
        precondition(!decoded.shouldReplaceCollisions)
        var arbitrated = decoded
        arbitrated.liveEdit = true
        arbitrated.libraries = [URL(fileURLWithPath: "/tmp/MirsaLiveEdit.dylib")]
        precondition(arbitrated.hasExplicitAddon(named: "mirsaliveedit.dylib"))
        print("PASS v2 collector integrity + human collision UX + options backward compat on Darwin")
    }
}
''')
            col_bin = tmp / "collision-plan56"
            subprocess.run([swiftc, *sdkflags, "-parse-as-library", str(col_driver), "-o", str(col_bin)], check=True, timeout=90)
            subprocess.run([str(col_bin)], check=True, timeout=20)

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
