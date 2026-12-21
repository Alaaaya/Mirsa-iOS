"""Bounded subprocesses for ephemeral CI simulator provisioning and fixtures."""
import math
import os
import signal
import subprocess
import sys


def bounded_run(args, *, timeout, check=False, **kwargs):
    """Like subprocess.run, with bounded process-group cleanup on timeout only."""
    if not math.isfinite(timeout) or timeout <= 0:
        raise ValueError("positive finite timeout required")
    kwargs["start_new_session"] = True
    process = subprocess.Popen(args, **kwargs)
    try:
        code = process.wait(timeout=timeout)
    except BaseException:
        # Do not stop a successfully booted simulator's service descendants.
        # On timeout/cancellation always escalate, even if the direct parent exits.
        for sig in (signal.SIGTERM, signal.SIGKILL):
            try:
                os.killpg(process.pid, sig)
            except (ProcessLookupError, PermissionError) as error:
                print("CI process-group cleanup: " + repr(error), file=sys.stderr)
            try:
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
        raise
    result = subprocess.CompletedProcess(args, code)
    if check:
        result.check_returncode()
    return result


if __name__ == "__main__":
    try:
        result = bounded_run(sys.argv[2:], timeout=float(sys.argv[1]))
        sys.exit(result.returncode if result.returncode >= 0 else 1)
    except subprocess.TimeoutExpired:
        print("CI command exceeded its per-call deadline", file=sys.stderr)
        sys.exit(124)
