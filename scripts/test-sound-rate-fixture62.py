#!/usr/bin/env python3
"""Compile the exact XCTest WAV writer and validate its headers independently."""
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import wave

ROOT = Path(__file__).resolve().parents[1]
source = (ROOT / "tests/SigningSoundWorkspaceTests.swift").read_text()
start = source.index("    private func exactRateWAV(")
end = source.index("\n    private func fixture()", start)
helper = source[start:end].replace("    private func ", "func ", 1)
compiler = shlex.split(os.environ.get("SWIFTC", shutil.which("swiftc") or "swiftc"))
with tempfile.TemporaryDirectory(prefix="mirsa62-sound-rate-") as temp:
    work = Path(temp)
    swift = work / "main.swift"
    swift.write_text("import Foundation\n" + helper + """
let root = URL(fileURLWithPath: CommandLine.arguments[1])
for rate: UInt32 in [4000, 7999, 8000, 96000, 96001] {
    try exactRateWAV(root.appendingPathComponent("rate-\\(rate).wav"), rate: rate)
}
""")
    binary = work / "writer"
    subprocess.run(compiler + [str(swift), "-o", str(binary)], check=True, timeout=90)
    subprocess.run([str(binary), str(work)], check=True, timeout=20)
    for rate in [4000, 7999, 8000, 96000, 96001]:
        with wave.open(str(work / ("rate-%s.wav" % rate))) as data:
            assert data.getframerate() == rate
            assert data.getnchannels() == 1 and data.getsampwidth() == 2
            assert data.getnframes() == 800
            assert len(data.readframes(800)) == 1600
    assert '("low.wav", 7999.0' in source and '("high.wav", 96001.0' in source
    assert 'for rate: UInt32 in [8000, 96000]' in source
print("PASS actual Swift WAV writer: exact below/at/above boundary rates, frames, channels and PCM bytes")
print("Apple AudioFile/AVAudioFile rate-policy XCTest remains required")
