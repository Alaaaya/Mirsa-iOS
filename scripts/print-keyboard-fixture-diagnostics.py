#!/usr/bin/env python3
"""Print bounded keyboard failure diagnostics, never the active output file."""
import os
from pathlib import Path
import stat
import sys

TAIL_BYTES = 16 * 1024
# Explicit inputs only. keyboard-fixture.log is the enclosing command's output.
FILES = (
    'stdout.log', 'stderr.log', 'launch.log', 'sample-command.log', 'simulator.log',
    'progress.json', 'result.json', 'KeyboardBarProgress.json',
    'KeyboardBarTests.json', 'FileProtectionObservation.json',
)


def main(directory):
    outputs = {(s.st_dev, s.st_ino) for s in (os.fstat(1), os.fstat(2))}
    for name in FILES:
        try:
            # Nonblocking open also prevents a stray FIFO from hanging diagnostics.
            fd = os.open(Path(directory) / name, os.O_RDONLY | os.O_NONBLOCK)
            with os.fdopen(fd, 'rb') as source:
                info = os.fstat(source.fileno())
                if not stat.S_ISREG(info.st_mode) or (info.st_dev, info.st_ino) in outputs:
                    continue
                # Snapshot size and bounded read cannot chase a growing input.
                source.seek(max(0, info.st_size - TAIL_BYTES))
                data = source.read(min(info.st_size, TAIL_BYTES))
        except OSError:
            continue
        sys.stdout.buffer.write(('\n=== ' + name + ' (last 16384 bytes) ===\n').encode())
        sys.stdout.buffer.write(data)
        sys.stdout.buffer.write(b'\n')
    sys.stdout.buffer.flush()


if __name__ == '__main__':
    main(sys.argv[1])
