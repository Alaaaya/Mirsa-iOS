"""Offline pixel verification against the three original attachments (ImageMagick 6).

Usage: python3 scripts/verify_alternate_icon_pixels.py /path/to/original/attachments
No input attachment or duplicate preview is shipped in the app.
"""
import hashlib
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SOURCES = {
    "Dark": "b7527bd946fc60200eef6701da6d39b01415cc4dcf8e0bdbeb3bfba04d52e554",
    "Yellow": "59a622f64d3601bae57236488942811fdd5b24c874581502ea2b162e1710143e",
    "Orange": "79ef8f7310a6061b88e8d57f1fd54fc48ba100b09f2f6c79c745bd2e447be5a4",
}

def verify(directory):
    for color, digest in SOURCES.items():
        matches = list(Path(directory).glob("*mirsa-icon-" + color.lower() + "_*.png"))
        assert len(matches) == 1, matches
        source = matches[0]
        assert hashlib.sha256(source.read_bytes()).hexdigest() == digest, source
        name = "MirsaIcon" + color
        folder = ROOT / ("ios-app/Assets.xcassets/" + name + ".appiconset")
        total = 0
        for size in (40, 58, 60, 80, 87, 120, 180, 1024):
            image = folder / (name + "-" + str(size) + ".png")
            command = ["convert", str(source)]
            if size != 1024:
                command += ["-filter", "Lanczos", "-resize", str(size) + "x" + str(size)]
            expected = subprocess.check_output(command + ["-depth", "8", "rgb:-"])
            actual = subprocess.check_output(["convert", str(image), "-depth", "8", "rgb:-"])
            assert actual == expected, image
            total += image.stat().st_size
            print(image.name, image.stat().st_size, hashlib.sha256(image.read_bytes()).hexdigest(), "pixels exact")
        print(name, "source PNG bytes", total)

if __name__ == "__main__":
    verify(sys.argv[1])
