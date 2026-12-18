"""Bounded SwiftPM phases with process-tree teardown before temporary cleanup."""
import os
import signal
import subprocess


def run_checked(command, *, timeout):
    """Reap the isolated compiler/test group before its package can be removed."""
    process = subprocess.Popen(command, start_new_session=True)
    try:
        returncode = process.wait(timeout=timeout)
    except BaseException:
        # Killing only swift leaves swift-frontend/index workers writing into the
        # TemporaryDirectory, hiding the original failure with a cleanup error.
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait()
        raise
    if returncode:
        raise subprocess.CalledProcessError(returncode, command)


def run_swift_tests(package):
    # A cold Apple SDK/module build has a different budget from test execution.
    # Keep the original 180-second test deadline and every discovered XCTest.
    run_checked(["swift", "build", "--build-tests", "--jobs", "2",
                 "--package-path", str(package)], timeout=600)
    run_checked(["swift", "test", "--skip-build",
                 "--package-path", str(package)], timeout=180)
