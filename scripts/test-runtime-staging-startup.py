#!/usr/bin/env python3
"""Exercise root-init handoff without starting tmux or touching staging data."""
import os
import pathlib
import pwd
import shlex
import subprocess
import tempfile

SOURCE = pathlib.Path(__file__).resolve().parents[1] / "backend/runtime-translate/start-staging.sh"
target = pwd.getpwuid(os.getuid()).pw_name
assert os.getuid() != 0, "Run as an unprivileged operator with passwordless sudo"
subprocess.run(["sudo", "-n", "true"], check=True)
source = SOURCE.read_text()
handoff = 'if [ "$(id -u)" -eq 0 ]; then\n exec /usr/sbin/runuser -u kit -- /bin/bash "$0" "$@"\nfi\n'
assert source.count(handoff) == 1
# CI's disposable runner account stands in for deployment account kit. Only the
# account literal changes; actual root, runuser, shell, PATH and UID are tested.
assert source.count("runuser -u kit") == 1
source = source.replace("runuser -u kit", "runuser -u " + shlex.quote(target))
with tempfile.TemporaryDirectory(prefix="staging-start-regression-") as tmp:
    root = pathlib.Path(tmp)
    root.chmod(0o755)
    marker = root / "uid"
    marker.touch(mode=0o600)
    stub = root / "tmux"
    stub.write_text('#!/bin/bash\nid -u > ' + shlex.quote(str(marker)) + '\nprintf "%s\\n" "$@" >> ' + shlex.quote(str(marker)) + '\n')
    stub.chmod(0o755)
    script = root / "start.sh"
    script.write_text(source)
    script.chmod(0o755)
    path = str(root) + ":" + os.environ["PATH"]
    def invoke(root_init):
        command = ["/usr/bin/env", "PATH=" + path, "/bin/bash", str(script)]
        if root_init:
            command = ["sudo", "-n"] + command
        subprocess.run(command, check=True, timeout=15)
        lines = marker.read_text().splitlines()
        assert lines[1:] == ["-L", "mirsa-runtime-staging25", "has-session", "-t", "staging"], lines
        return int(lines[0])
    assert invoke(False) == os.getuid(), "Normal operator launch changed identity"
    assert invoke(True) == os.getuid(), "Root init failed to drop identity before tmux"
    # Negative control: old launcher executes tmux as root. A static substring
    # assertion alone would miss broken privilege handoff or lost PATH.
    script.write_text(source.replace(handoff.replace("runuser -u kit", "runuser -u " + shlex.quote(target)), ""))
    assert invoke(True) == 0, "Negative control did not reproduce old root execution"
    subprocess.run(["sudo", "-n", "chown", str(os.getuid()) + ":" + str(os.getgid()), str(marker)], check=True)
print("PASS normal launch, real root handoff, existing-session namespace, old-launcher negative control")
