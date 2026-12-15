#!/usr/bin/env python3
"""Portable caller contracts plus production FD/writer tests, NOT an ObjC/iOS build."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
loader = (root / "ios-app/Apps/GuestLoader.m").read_text()
view = (root / "ios-app/Apps/AppsView.swift").read_text()
helper = (root / "ios-app/Apps/MirsaNotesReadProbe.m").read_text()
project = (root / "project.yml").read_text()
launch = loader[loader.index("int MirsaGuestLaunchIfRequested"):loader.index("int MirsaRelaunchSelf")]
consume = launch.index('[d removeObjectForKey:@"mirsa.notesProbe.nextGuestID"]')
persist = launch.index("notesProbe = [d synchronize]", consume)
create = launch.index("notesReportFD = MirsaNotesHostReport(d)")
home = launch.index("MirsaPrepareDataDir(dataPath)")
begin = launch.index("bool notesProbeStarted = MirsaNotesReadProbeBegin")
close = launch.index("close(notesReportFD)", begin)
load = launch.index("void *handle = dlopen")
discover = launch.index("if (notesProbeStarted) MirsaNotesReadProbeDiscoverLoadedClass()")
failure = launch.index("if (!handle)", discover)
entry = launch.index("guest_main_t entry")
assert consume < persist < create < home < begin < close < load < discover < failure < entry
assert launch.count("MirsaNotesReadProbeDiscoverLoadedClass()") == 1
assert '[[guest bundleIdentifier] isEqualToString:@"com.burbn.instagram"]' in launch
assert "if (notesProbe) notesReportFD" in launch
assert "getenv(\"HOME\"), dataPath.fileSystemRepresentation" in launch
assert launch.index("dlerror()") < discover # Preserve original loader failure.
host = loader[loader.index("static int MirsaNotesHostReport"):loader.index("/// Returns only")]
assert "realpath(NSHomeDirectory().fileSystemRepresentation" in host
assert host.count("O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC") == 3
assert 'openat(diagnostics, name.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600)' in host
assert "O_TRUNC" not in host and "dataPath" not in host
assert '@AppStorage("mirsa.notesProbe.nextGuestID") private var notesProbeNextGuestID = ""' in view
assert 'if app.id == "com.burbn.instagram"' in view
assert 'diagnosticShareURL =' in view and '.sheet(item: Binding(get: { diagnosticShareURL' in view
assert "actual_read_URL=UNAVAILABLE" in helper and "hooks_installed=0 instance_values_read=0" in helper
assert '#include "MirsaNotesReadProbe.h"' in loader
assert "      - path: ios-app\n" in project
for name in ["MirsaNotesReadProbe.m", "MirsaNotesReadProbe.h", "MirsaNotesReadProbeCore.h", "GuestLoader.m", "MirsaLaunchGeneration.h"]:
    assert (root / "ios-app/Apps" / name).is_file()
    assert "- Apps/" + name not in project
with tempfile.TemporaryDirectory(prefix="mirsa-notes-contract-") as temp:
    exe = str(Path(temp) / "core")
    subprocess.run(["cc", "-std=c11", "-D_GNU_SOURCE", "-Wall", "-Wextra", "-Werror",
        "-fsanitize=address,undefined", str(root / "tests/MirsaNotesReadProbeCoreTests.c"), "-o", exe], check=True)
    subprocess.run([exe], check=True)
subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-parse", str(root / "ios-app/Apps/AppsView.swift")], check=True)
print("PASS caller source contracts: IG-only default-off opt-in, persistent consume, exclusive host report before HOME, Begin/close/dlopen/discover on success and failure, existing share sheet")
print("PASS native source inclusion manifest: recursive ios-app includes probe implementation/headers, loader and generation helper")
print("LIMIT Objective-C/UIKit native compilation and actual device lifecycle require coordinator build")
