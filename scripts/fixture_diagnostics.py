#!/usr/bin/env python3
"""Bounded, nonrecursive fixture diagnostics. Never read an active output inode."""
import os
from pathlib import Path
import stat
import sys

TAIL_BYTES = 16 * 1024
# Explicit names only: no globs, directory traversal or screenshots on stdout.
DIAGNOSTIC_NAMES = (
    "launch.log", "stdout.log", "stderr.log", "sample-command.log",
    "main-thread-sample.txt", "simulator.log", "progress.json", "result.json",
    "KeyboardBarProgress.json", "KeyboardBarTests.json",
    "FileProtectionObservation.json", "row-frame-dump.json",
)


def emit_tail(path, output=None, limit=TAIL_BYTES):
    """Read a fixed snapshot tail, excluding stdout/stderr and nonregular files."""
    if output is None:
        output = sys.stdout
    active = set()
    for stream in (output, sys.stdout, sys.stderr):
        try:
            info = os.fstat(stream.fileno())
            active.add((info.st_dev, info.st_ino))
        except (AttributeError, OSError, ValueError):
            pass
    flags = os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0)
    try:
        descriptor = os.open(path, flags)
    except OSError:
        return False
    info = os.fstat(descriptor)
    if not stat.S_ISREG(info.st_mode) or (info.st_dev, info.st_ino) in active:
        os.close(descriptor)
        return False
    with os.fdopen(descriptor, "rb") as source:
        # Bound against the initial size even if another process appends.
        count = min(info.st_size, limit)
        source.seek(info.st_size - count)
        data = source.read(count)
    output.write("\n=== %s (tail, at most %d bytes) ===\n" % (Path(path).name, limit))
    output.write(data.decode("utf-8", errors="replace"))
    output.write("\n")
    output.flush()
    return True


def emit_directory(path):
    for name in DIAGNOSTIC_NAMES:
        emit_tail(Path(path) / name)


if __name__ == "__main__":
    emit_directory(sys.argv[1])
