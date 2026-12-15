#!/usr/bin/env python3
"""Compile production C generation helper; parse Swift and verify integration guards.
Not a UIKit/LaunchServices build or device execution."""
from pathlib import Path
import os, subprocess, tempfile
r = Path(__file__).resolve().parents[1]
store = (r / "ios-app/Apps/AppsStore.swift").read_text()
view = (r / "ios-app/Apps/AppsView.swift").read_text()
loader = (r / "ios-app/Apps/GuestLoader.m").read_text()
with tempfile.TemporaryDirectory(prefix="mirsa-launch-") as d:
    exe = str(Path(d) / "launch-tests")
    subprocess.run(["cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-fsanitize=undefined",
        str(r / "tests/MirsaLaunchGenerationRegression.c"), "-o", exe], check=True)
    subprocess.run([exe], check=True)
subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-parse",
    str(r / "ios-app/Apps/AppsStore.swift"), str(r / "ios-app/Apps/AppsView.swift")], check=True)
launch = store[store.index("    // MARK: Launch"):store.index("    /// Last loader error")]
assert "guestLaunchSigningToken == token" in launch
assert "accountGeneration == signingAccountGeneration" in launch
assert "UIApplication.shared.applicationState == .active" in launch
assert launch.index("let token = guestLaunchToken") < launch.index("await Task.detached")
after_sign = launch[launch.index("await Task.detached"):launch.index("Self.freshInodes")]
assert "MirsaGuestLaunchCurrent(token)" in after_sign
assert "deletingApps.isEmpty, busy == nil" in launch
assert "guestLaunchReservationToken = token" in launch
fallback = launch[launch.index("private func relaunchViaNotification"):]
assert fallback.index("guard granted else") < fallback.index("center.add(req)")
assert fallback.index("guard error == nil") < fallback.index('NSSelectorFromString("suspend")')
assert "try? await Task.sleep" not in launch
assert "aircard.guest.relaunch." in fallback
for terminal in ['UIControl().sendAction', 'exit(0)']:
    before = fallback[:fallback.index(terminal)]
    assert "guard MirsaGuestLaunchCurrent(token) != 0 else { return }" in before[-230:]
native = loader[loader.index("int MirsaRelaunchSelf"):loader.index("// Targeted, read-only local query")]
assert native.count("raise(SIGKILL)") == 1
assert "if (ok && MirsaGuestLaunchCurrent(token)) { raise(SIGKILL); }" in native
assert "dispatch_get_main_queue()" in native
assert "for (int i = 0; i < 2" not in native
assert "dispatch_after" not in native # Removed unacknowledged legacy blind-kill timer.
assert "isEqualToString:MirsaLaunchOwner(token)" in loader
assert 'if ph == .background { store.cancelGuestLaunch(background: true) }' in view
assert ".onChange(of: launchTabActive)" in view
for state in ["showSettings", "showCalculator", "showPicker", "showURLImport", "showBrowser", "segment"]:
    assert ".onChange(of: " + state + ")" in view
print("PASS integration source guards: sign/account/busy, denial/add-error, fallback/suspend/exit/native completion, token-owned keys and notifications, navigation/background hooks")
print("LIMIT native Objective-C/UIKit/LaunchServices compilation and device lifecycle remain unverified")
