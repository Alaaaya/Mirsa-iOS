#!/usr/bin/env python3
"""Print bounded diagnostic tails without ever reading our output inode."""
import os
from pathlib import Path
import stat
import sys

def emit(directory, stream=sys.stdout, max_bytes=16384, max_files=16):
    destination = os.fstat(stream.fileno())
    root = Path(directory).resolve()
    printed = 0
    for path in sorted(root.iterdir()):
        if printed >= max_files:
            break
        if path.suffix not in (".log", ".json") or path.is_symlink():
            continue
        try:
            descriptor = os.open(path, os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0))
            with os.fdopen(descriptor, "rb") as source:
                info = os.fstat(source.fileno())
                if not stat.S_ISREG(info.st_mode):
                    continue
                if (info.st_dev, info.st_ino) == (destination.st_dev, destination.st_ino):
                    continue
                source.seek(max(0, info.st_size-max_bytes))
                data = source.read(max_bytes)
        except OSError:
            continue
        stream.write("\nFILE " + path.name + "\n")
        stream.write(data.decode("utf-8", "replace"))
        stream.write("\n")
        stream.flush()
        printed += 1
    return printed

if __name__ == "__main__":
    emit(sys.argv[1])
