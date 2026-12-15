#!/usr/bin/env python3
"""Compile and execute the unmodified production deletion helper on fixture trees.

Requires Swift on macOS or Linux. Does not compile the iOS application or touch a device.
"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

repo = Path(__file__).resolve().parent.parent
source = (repo / "ios-app/Apps/AppsStore.swift").read_text()
start = source.index("enum GuestDeletionSafety {")
end = source.index("\nenum ContainerInstallConflictChoice", start)
compiler = os.environ.get("SWIFTC") or shutil.which("swiftc")
if not compiler:
    raise SystemExit("Set SWIFTC to a Swift compiler")
imports = "import Foundation\n#if canImport(Darwin)\nimport Darwin\n#else\nimport Glibc\n#endif\n"
cleanup = source.split("    static func cleanNestedLeftovers() {", 1)[1].split("    static func appDir", 1)[0]
assert "removeItem" not in cleanup and "unlink" not in cleanup
backups = (repo / "ios-app/Apps/Backups.swift").read_text()
strict = backups.split("func backupDataForDeletion", 1)[1].split("/// Replaces", 1)[0]
assert "app.name" not in strict and "dropFirst" not in strict and "removeItem" not in strict
assert "backupDirectory(sandbox: Self.hostSandboxRoot" in strict
# Source contracts cover actor reentrancy around backup/uninstall suspension.
launch = source.split("    func launch(_ app: ManagedApp) {", 1)[1].split("    func confirmLaunch", 1)[0]
confirm = source.split("    func confirmLaunch(_ app: ManagedApp) {", 1)[1].split("    var lastLaunchError", 1)[0]
for body in [launch, confirm]:
    assert "guard deletingApps.isEmpty, busy == nil else" in body
    assert body.index("guard deletingApps.isEmpty") < body.index("containerReplacementInFlight")
assert launch.index('busy = L.t("busy.signing")') < launch.index("Task {")
deletion = source.split("    func delete(_ app: ManagedApp", 1)[1].split("    private func removeLocalApp", 1)[0]
postbackup = deletion.split("try await GuestDeletionSafety.requireBackup", 1)[1]
assert postbackup.index("guard !Self.containerIsLoadedOrLaunching(current.id)") < postbackup.index("SideloadService.uninstall")
assert postbackup.rindex("guard !Self.containerIsLoadedOrLaunching(current.id)") > postbackup.index("SideloadService.uninstall")
assert postbackup.rindex("guard !Self.containerIsLoadedOrLaunching(current.id)") < postbackup.index("try removeLocalApp")
print("PASS launch/deletion actor-reentrancy source contracts")
with tempfile.TemporaryDirectory(prefix="guest-delete-tests-") as temporary:
    folder = Path(temporary)
    swift = folder / "main.swift"
    swift.write_text(imports + source[start:end] + (repo / "scripts/guest-deletion-fixtures.swift").read_text())
    executable = folder / "fixtures"
    subprocess.run([compiler, str(swift), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
print("PASS startup cleanup disabled and deletion backup has no display-name path or pruning")
