#!/usr/bin/env python3
"""Validate the actual dynamic MP3 runtime dependency in a device IPA."""
import plistlib
import struct
import sys
import zipfile

INSTALL_NAME = "@rpath/SigningMP3Codec.framework/SigningMP3Codec"


def commands(data, filetype):
    # Device packaging is arm64-only. Follow the same bounded thin Mach-O checks
    # as the existing embedded-library verifier, not a raw byte-string search.
    assert len(data) >= 32, "truncated MP3 dependency Mach-O"
    header = struct.unpack_from("<8I", data)
    assert header[0] == 0xFEEDFACF and header[1] == 0x100000C, "expected arm64 Mach-O"
    assert header[3] == filetype, "wrong MP3 dependency Mach-O type"
    end = 32 + header[5]
    assert end <= len(data), "truncated load commands"
    offset = 32
    result = []
    for _ in range(header[4]):
        assert offset + 8 <= end, "truncated load command"
        command, size = struct.unpack_from("<II", data, offset)
        assert size >= 8 and size % 8 == 0 and offset + size <= end, "invalid load command"
        result.append((command, data[offset:offset + size]))
        offset += size
    assert offset == end, "load command size mismatch"
    return result


def command_string(command, minimum):
    assert len(command) >= minimum
    start = struct.unpack_from("<I", command, 8)[0]
    assert minimum <= start < len(command)
    stop = command.index(b"\0", start)
    return command[start:stop].decode("utf-8")


def verify(path):
    with zipfile.ZipFile(path) as archive:
        assert archive.testzip() is None, "IPA ZIP CRC failure"
        names = archive.namelist()
        assert len(names) == len(set(names)), "duplicate IPA entry"
        app = "Payload/Mirsa.app/"
        info = plistlib.loads(archive.read(app + "Info.plist"))
        main = commands(archive.read(app + info["CFBundleExecutable"]), 2)
        loads = [command_string(raw, 24) for kind, raw in main if kind == 0xC]
        assert INSTALL_NAME in loads, "main executable does not load the MP3 encoder"
        rpaths = [command_string(raw, 12) for kind, raw in main if kind == 0x8000001C]
        assert "@executable_path/Frameworks" in rpaths, "MP3 framework search path missing"
        framework = app + "Frameworks/SigningMP3Codec.framework/"
        assert framework + "SigningMP3Codec" in names, "MP3 encoder framework missing from IPA"
        framework_info = plistlib.loads(archive.read(framework + "Info.plist"))
        assert framework_info.get("CFBundleExecutable") == "SigningMP3Codec"
        assert framework_info.get("CFBundlePackageType") == "FMWK"
        data = archive.read(framework + "SigningMP3Codec")
        library = commands(data, 6)
        identifiers = [command_string(raw, 24) for kind, raw in library if kind == 0xD]
        assert identifiers == [INSTALL_NAME], "MP3 framework install name mismatch"
        platforms = [struct.unpack_from("<I", raw, 8)[0]
                     for kind, raw in library if kind == 0x32]
        assert platforms == [2], "MP3 encoder must target iOS devices, not simulator"
        signatures = [struct.unpack_from("<II", raw, 8)
                      for kind, raw in library if kind == 0x1D]
        assert len(signatures) == 1, "MP3 framework code signature missing"
        start, size = signatures[0]
        assert start > 0 and size > 0 and start + size <= len(data), "invalid MP3 signature range"
        assert archive.read(app + "LAME-COPYING.txt"), "MP3 encoder license missing"
        assert archive.read(app + "SigningMP3Codec/Package.swift"), "relinkable MP3 sources missing"
        assert archive.read(app + "SigningMP3Codec/Sources/SigningMP3Codec/include/lame.h")
        assert any(name.startswith(app + "SigningMP3Codec/") and name.endswith(".tar.gz")
                   for name in names), "upstream MP3 source archive missing"
    return "Embedded arm64 iOS MP3 framework, load command, signature and sources verified"


if __name__ == "__main__":
    print(verify(sys.argv[1]))
