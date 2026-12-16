#!/usr/bin/env python3
"""Compile & run MirsaIGStorageRepair56 logic + UI wiring tests.
On Darwin additionally typechecks MirsaIGStorageRepairModel56 + MirsaIGStorageRepairSheet56
against real SwiftUI and runs model lifecycle/guest-active/no-auto-select tests.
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
REPAIR_SWIFT = "ios-app/Apps/MirsaIGStorageRepair56.swift"
APPS_VIEW = "ios-app/Apps/AppsView.swift"
APPS_STORE = "ios-app/Apps/AppsStore.swift"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--report", type=pathlib.Path)
    args = parser.parse_args()

    repair_src = (ROOT / REPAIR_SWIFT).read_text()
    apps_view_src = (ROOT / APPS_VIEW).read_text()
    apps_store_src = (ROOT / APPS_STORE).read_text()

    # Static source guarantees: no auto-repair on launch, Repair UI wired, no Date hook.
    assert "MirsaIGStorageRepairSheet56(app: app, store: store)" in apps_view_src
    assert 'tr("Repair Instagram storage"' in apps_view_src
    assert "igStorageRepairApp56 = app" in apps_view_src
    assert "static func containerIsLoadedOrLaunching(_ id: String) -> Bool" in apps_store_src
    assert "Repair Instagram storage" in repair_src
    assert "Europe/Berlin" in repair_src
    assert "applyStep0" in repair_src

    # Verify AppsStore.launch / confirmLaunch does NOT automatically invoke MirsaIGStorageRepair56.
    assert "MirsaIGStorageRepair56" not in apps_store_src
    print("PASS static AppsView/AppsStore/MirsaIGStorageRepair56 wiring and no automatic repair on launch")

    swiftc = os.environ.get("SWIFTC") or shutil.which("swiftc")
    sdkflags = []
    if platform.system() == "Darwin":
        swiftc = subprocess.check_output(["xcrun", "--sdk", "macosx", "--find", "swiftc"], text=True).strip()
        sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        sdkflags = ["-sdk", sdk, "-target", "x86_64-apple-macosx13.0"]

    report = {
        "platform": platform.system(),
        "repairSwiftSHA256": hashlib.sha256(repair_src.encode()).hexdigest(),
        "coreTestsPassed": False,
        "nativeSwiftUITypecheck": False,
        "modelLifecyclePassed": False,
    }

    with tempfile.TemporaryDirectory(prefix="ig-repair56-tests-") as td:
        tmp = pathlib.Path(td)
        # 1. Core Stage 0-3 + Step 0 Berlin TZ + security tests
        core_bin = tmp / "ig-repair56-core"
        subprocess.run(
            [swiftc, *sdkflags, "-swift-version", "5", "-D", "MIRSA_IG_REPAIR56_TESTS",
             "-parse-as-library", str(ROOT / REPAIR_SWIFT), str(ROOT / "tests/MirsaIGStorageRepair56Tests.swift"),
             "-o", str(core_bin)],
            check=True, timeout=120
        )
        subprocess.run([str(core_bin)], check=True, timeout=30)
        report["coreTestsPassed"] = True

        # 2. Extract MirsaIGStorageRepairModel56 and test guest-active guard + empty Step 0 selection + non-auto-escalation
        model_start = repair_src.index("@MainActor\nprivate final class MirsaIGStorageRepairModel56")
        sheet_start = repair_src.index("struct MirsaIGStorageRepairSheet56: View")
        core_only = repair_src[:repair_src.index("#if canImport(SwiftUI)")]
        model_block = repair_src[model_start:sheet_start].replace(
            "private final class MirsaIGStorageRepairModel56",
            "final class MirsaIGStorageRepairModel56"
        )
        model_block = model_block.replace("store.launch(app)", "")
        shells = """
import Foundation
@propertyWrapper struct Published<T> { var wrappedValue: T }
protocol ObservableObject: AnyObject {}
struct ManagedApp: Identifiable { let id: String }
final class PortableBackup43Ownership {
    static let shared = PortableBackup43Ownership()
    func beginMutation() throws -> UUID { UUID() }
    func endMutation(_ id: UUID) {}
}
@MainActor final class AppsStore {
    static var rootOverride = URL(fileURLWithPath: "/tmp")
    static var loadedOverride = false
    var busy: String? = nil
    static func dataDir(_ id: String) -> URL { rootOverride }
    static func containerIsLoadedOrLaunching(_ id: String) -> Bool { loadedOverride }
    func beginIGQuarantineLease55() -> UUID? { busy == nil ? UUID() : nil }
    func endIGQuarantineLease55(_ id: UUID) {}
}
func tr(_ en: String, _ ar: String) -> String { en }
"""
        model_test = """
@main struct ModelChecks {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ig-model56-\\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("Library/Application Support/52490819561/Misc/opaque.dat")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        let win = MirsaIGStorageRepair56.berlinTargetWindowEpoch()
        var ts = [timespec(tv_sec: time_t(win.start + 3600), tv_nsec: 0), timespec(tv_sec: time_t(win.start + 3600), tv_nsec: 0)]
        _ = file.path.withCString { utimensat(AT_FDCWD, $0, &ts, AT_SYMLINK_NOFOLLOW) }

        AppsStore.rootOverride = root
        let store = AppsStore()
        let app = ManagedApp(id: "com.burbn.instagram")
        let model = MirsaIGStorageRepairModel56(app: app, store: store)
        precondition(model.stage == .dateModifiedFiles)
        for _ in 0..<200 where model.step0Loading {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(!model.step0Loading && model.step0Candidates.count == 1)
        precondition(model.selectedStep0Paths.isEmpty, "Opaque Step 0 file must NEVER auto-select!")
        // Guest running blocks apply
        AppsStore.loadedOverride = true
        model.toggleStep0Selection(model.step0Candidates[0].relativePath)
        model.applyCurrentStage()
        precondition(model.message?.contains("Restart Mirsa") == true && !model.didApplyStage)
        AppsStore.loadedOverride = false
        model.applyCurrentStage()
        precondition(model.didApplyStage && model.stage == .dateModifiedFiles, "Must NOT auto-advance without explicit user tap")
        // Clean up receipt from standard defaults
        for r in model.receipts { model.restore(r) }
        print("PASS MirsaIGStorageRepairModel56: empty Step 0 default selection, guest-active refusal, manual stage advance")
    }
}
"""
        model_swift = tmp / "ModelTests.swift"
        model_swift.write_text(core_only + "\n" + shells + "\n" + model_block + "\n" + model_test)
        model_bin = tmp / "ig-repair56-model"
        subprocess.run(
            [swiftc, *sdkflags, "-swift-version", "5", "-parse-as-library", str(model_swift), "-o", str(model_bin)],
            check=True, timeout=120
        )
        subprocess.run([str(model_bin)], check=True, timeout=30)
        report["modelLifecyclePassed"] = True

        # 3. On Darwin, full SwiftUI -typecheck of the exact MirsaIGStorageRepair56.swift UI!
        if platform.system() == "Darwin":
            ui_shells = """
import SwiftUI
struct ManagedApp: Identifiable { let id: String }
final class PortableBackup43Ownership {
    static let shared = PortableBackup43Ownership()
    func beginMutation() throws -> UUID { UUID() }
    func endMutation(_ id: UUID) {}
}
@MainActor final class AppsStore: ObservableObject {
    var busy: String? = nil
    static func dataDir(_ id: String) -> URL { URL(fileURLWithPath: "/tmp") }
    static func containerIsLoadedOrLaunching(_ id: String) -> Bool { false }
    func beginIGQuarantineLease55() -> UUID? { UUID() }
    func endIGQuarantineLease55(_ id: UUID) {}
    func launch(_ app: ManagedApp) {}
}
struct AuroraBackground: View { let paused: Bool; var body: some View { EmptyView() } }
extension View { func mirsaSheetBackground() -> some View { self } }
func tr(_ en: String, _ ar: String) -> String { en }
"""
            ui_check = tmp / "UIPlaceholders.swift"
            ui_check.write_text(ui_shells)
            subprocess.run(
                [swiftc, *sdkflags, "-swift-version", "5", "-typecheck",
                 str(ui_check), str(ROOT / REPAIR_SWIFT)],
                check=True, timeout=120
            )
            report["nativeSwiftUITypecheck"] = True
            print("PASS native Darwin SwiftUI -typecheck of MirsaIGStorageRepair56.swift")

    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
