#!/usr/bin/env python3
"""Portable contract/probe tests. Not an iOS helper-lifecycle or device certification."""
import json
import os
from pathlib import Path
import plistlib
import platform
import shlex
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
# These are host executables, not XCTest or iOS-device binaries. Pin the
# macOS SDK explicitly even if the surrounding build exports an iPhone SDK.
HOST_ENV = os.environ.copy()
SWIFTC = [os.environ.get("SWIFTC", "swiftc")]
CC = ["cc"]
SWIFT_FLAGS = []
if platform.system() == "Darwin":
    for key in ("SDKROOT", "IPHONEOS_DEPLOYMENT_TARGET", "MACOSX_DEPLOYMENT_TARGET"):
        HOST_ENV.pop(key, None)
    sdk = subprocess.check_output(
        ["xcrun", "--sdk", "macosx", "--show-sdk-path"], env=HOST_ENV, text=True).strip()
    target = f"{platform.machine()}-apple-macosx13.0"
    SWIFTC = ["xcrun", "--sdk", "macosx", "swiftc"]
    SWIFT_FLAGS = ["-sdk", sdk, "-target", target]
    CC = ["xcrun", "--sdk", "macosx", "clang", "-isysroot", sdk, "-target", target]


def run(command, **kwargs):
    return subprocess.run(command, env=HOST_ENV, **kwargs)

with tempfile.TemporaryDirectory(prefix="mirsa-jit68-") as td:
    td = Path(td)
    exe = td / "contract"
    wire = td / "swift-request.json"
    run([*SWIFTC, *SWIFT_FLAGS, str(ROOT/"ios-app/Apps/MirsaJITContract68.swift"),
        str(ROOT/"scripts/jit-contract68-fixture.swift"), "-o", str(exe)], check=True)
    run(shlex.split(os.environ.get("SWIFT_RUNNER", "")) + [str(exe), str(wire)], check=True)
    request = json.loads(wire.read_text())
    assert set(request) == {"nonce","hostPID","hostBundleID","hostExecutable","issuedAt","expiresAt","pairing","targetHost"}
    assert request["pairing"] == "AQID"
    run([*SWIFTC,"-frontend","-parse", *SWIFT_FLAGS,
        str(ROOT/"ios-app/Apps/MirsaJITCoordinator68.swift"),
        str(ROOT/"jit-helper68/JITHelperViewController68.swift")], check=True)
    c = td/"probe.c"
    c.write_text('extern int MirsaJIT68Probe(unsigned); extern int MirsaJIT68HostEntitled(void); int main(void) { return MirsaJIT68Probe(26) != -1 || MirsaJIT68HostEntitled() != 0; }')
    run([*CC,"-std=c11","-Wall","-Wextra","-Werror",
        str(ROOT/"ios-app/Apps/MirsaJITCapability68.c"),str(c),"-o",str(td/"probe")],check=True)
    run([str(td/"probe")],check=True)
    # A tiny presentation stand-in tests orchestration only, NOT UIKit APIs.
    stub = td/"coordinator.swift"
    stub.write_text((ROOT/"ios-app/Apps/MirsaJITCoordinator68.swift").read_text()
        .replace("import UIKit", "@MainActor final class UIViewController {}")
        .replace("import Darwin", "import Foundation\n#if canImport(Glibc)\nimport Glibc\n#else\nimport Darwin\n#endif"))
    obj = td/"probe.o"
    run([*CC,"-c",str(ROOT/"ios-app/Apps/MirsaJITCapability68.c"),
        "-o",str(obj)],check=True)
    coordinatorExe=td/"coordinator"
    run([*SWIFTC, *SWIFT_FLAGS, str(ROOT/"ios-app/Apps/MirsaJITContract68.swift"), str(stub),
        str(ROOT/"scripts/jit-coordinator68-fixture.swift"), str(obj),
        "-o", str(coordinatorExe)],check=True)
    run(shlex.split(os.environ.get("SWIFT_RUNNER", "")) + [str(coordinatorExe)],check=True)

info=plistlib.loads((ROOT/"jit-helper68/Info.plist").read_bytes())
assert info["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.ui-services"
assert "com.alaa.mirsa.jit-request" in info["NSExtension"]["NSExtensionAttributes"]["NSExtensionActivationRule"]
coordinator=(ROOT/"ios-app/Apps/MirsaJITCoordinator68.swift").read_text()
assert "MirsaJIT68Probe" in coordinator
assert "MirsaRelaunchSelf(" not in coordinator
assert "UserDefaults" not in coordinator
assert "isCurrent: @escaping () -> Bool" in coordinator
assert "-> MirsaJITCancellation68" in coordinator
assert "func cancel()" in coordinator
assert ".ready(" not in coordinator
assert "presenter.present(" not in coordinator
assert "UIActivityViewController(" not in coordinator
assert "MirsaJITRequest68(" not in coordinator
helper=(ROOT/"jit-helper68/JITHelperViewController68.swift").read_text()
start=helper.index("    override func viewDidAppear")
end=helper.index("    private func receive()",start)
assert "await receive()" not in helper[start:end]
rust=(ROOT/"rust-core/src/jit_helper68.rs").read_text()
start=rust.index('pub unsafe extern "C" fn al_jit68_helper_run')
end=rust.index("#[cfg(test)]",start)
assert "helper_transport_unavailable" in rust[start:end]
assert "run(&" not in rust[start:end]
assert "from_raw_parts" not in rust[start:end]
print("JIT68 portable tests passed. Helper transport is disabled; JIT is NOT functional. UIKit typecheck and extension lifecycle remain unverified.")
