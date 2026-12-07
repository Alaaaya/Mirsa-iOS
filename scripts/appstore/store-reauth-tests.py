#!/usr/bin/env python3
"""Compile and execute the unchanged production store actor against offline boundary mocks.
This is not an iOS SDK build. No network or account traffic is performed.
"""
import argparse
import os
import sys
import re
from pathlib import Path
import shutil
import subprocess
import tempfile

def run(args, cwd):
    subprocess.run([str(a) for a in args], cwd=cwd, check=True)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--frontend", default=os.environ.get("SWIFT_FRONTEND") or shutil.which("swift-frontend") or "swift-frontend")
    parser.add_argument("--clang", default=os.environ.get("CLANG") or shutil.which("clang") or "clang")
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--native", action="store_true", help="Use the full installed Swift compiler, with mocked service boundaries")
    args = parser.parse_args()
    frontend = Path(shutil.which(args.frontend) or args.frontend).resolve()
    lib = frontend.parent.parent / "lib/swift/linux"
    fixtures = args.repo / "scripts/appstore/fixtures/store-reauth2042"
    with tempfile.TemporaryDirectory(prefix="store-reauth2042-") as name:
        cwd = Path(name)
        for file in fixtures.glob("*.swift"):
            shutil.copy2(file, cwd / file.name)
        shutil.copy2(args.repo / "ios-app/AppStore/StoreClient.swift", cwd / "StoreClient.swift")
        if sys.platform == "darwin" or args.native:
            compiler = shutil.which("swiftc") or "swiftc"
            for module in ("ApplePackage", "Security", "XCTest"):
                run([compiler, "-emit-module", "-emit-object", "-parse-as-library",
                     "-module-name", module, module + ".swift", "-o", module + ".o"], cwd)
            common = [compiler, "-swift-version", "5", "-parse-as-library", "-I", cwd]
            run([*common, "StoreClient.swift", "Stubs.swift", "Main.swift",
                 "ApplePackage.o", "Security.o", "-o", "harness"], cwd)
            run([cwd / "harness"], cwd)
            wrapper = (args.repo / "ios-app/AppStore/StoreOnDeviceClient.swift").read_text()
            (cwd / "StoreOnDeviceClient.swift").write_text(("import FoundationNetworking\n" if sys.platform != "darwin" else "") + wrapper)
            selection = (args.repo / "tests/StoreActiveSelectionTests.swift").read_text()
            selection = re.sub(r"#if canImport\(MirsaStoreKit\)[\s\S]*?#endif", "", selection)
            (cwd / "Selection.swift").write_text(selection)
            methods = re.findall(r"func (test\w+)\(", selection)
            (cwd / "SelectionMain.swift").write_text(
                "import Foundation\n@main struct Main { static func main()async throws { "
                "let tests=StoreActiveSelectionTests();\n" +
                "\n".join("try await tests." + method + "()" for method in methods) +
                '\nprint("PASS ' + str(len(methods)) +
                ' production account selection test bodies (fatal assertion adapter)") } }\n')
            run([*common, "StoreClient.swift", "Stubs.swift", "StoreOnDeviceClient.swift",
                 "Selection.swift", "SelectionMain.swift", "XCTest.o", "ApplePackage.o",
                 "Security.o", "-o", "selection"], cwd)
            run([cwd / "selection"], cwd)
            return
        # Import-only modules for a reduced Linux toolchain. No C APIs cross these boundaries.
        imports = cwd / "imports"
        imports.mkdir()
        (imports / "empty.h").write_text("")
        (imports / "module.modulemap").write_text("\n".join(
            'module ' + module + ' [system] { header "empty.h" export * }'
            for module in ("Dispatch", "CDispatch", "_FoundationCShims", "_FoundationICU")))
        resource = subprocess.check_output([args.clang, "-print-resource-dir"], text=True).strip()
        flags = ["-I", cwd, "-I", imports, "-Xcc", "-resource-dir", "-Xcc", resource]
        for module in ("ApplePackage", "Security", "XCTest"):
            run([frontend, "-emit-module", "-emit-object", "-parse-as-library",
                 "-module-name", module, *flags, module + ".swift", "-o", module + ".o"], cwd)
        run([frontend, "-emit-object", "-whole-module-optimization", "-parse-as-library",
             "-swift-version", "5", *flags, "StoreClient.swift", "Stubs.swift", "Main.swift",
             "-o", "Harness.o"], cwd)
        libraries = ["swiftCore", "swiftSwiftOnoneSupport", "swift_Concurrency", "swiftGlibc",
                     "Foundation", "FoundationNetworking", "FoundationEssentials", "FoundationInternationalization",
                     "swiftDispatch", "dispatch"]
        run([args.clang, lib / "x86_64/swiftrt.o", "Harness.o", "ApplePackage.o", "Security.o",
             "-L", lib, "-Wl,-rpath," + str(lib),
             *["-l" + library for library in libraries], "-o", "harness"], cwd)
        run([cwd / "harness"], cwd)
        # Only the Linux import and test-module import are adapted, not method bodies.
        wrapper = (args.repo / "ios-app/AppStore/StoreOnDeviceClient.swift").read_text()
        (cwd / "StoreOnDeviceClient.swift").write_text("import FoundationNetworking\n" + wrapper)
        selection = (args.repo / "tests/StoreActiveSelectionTests.swift").read_text()
        selection = re.sub(r"#if canImport\(MirsaStoreKit\)[\s\S]*?#endif", "", selection)
        (cwd / "Selection.swift").write_text(selection)
        methods = re.findall(r"func (test\w+)\(", selection)
        (cwd / "SelectionMain.swift").write_text(
            "import Foundation\n@main struct Main { static func main()async throws { "
            "let tests=StoreActiveSelectionTests();\n" +
            "\n".join("try await tests." + method + "()" for method in methods) +
            '\nprint("PASS ' + str(len(methods)) +
            ' production account selection test bodies (fatal assertion adapter)") } }\n')
        run([frontend, "-emit-object", "-whole-module-optimization", "-parse-as-library",
             "-swift-version", "5", *flags, "StoreClient.swift", "Stubs.swift",
             "StoreOnDeviceClient.swift", "Selection.swift", "SelectionMain.swift",
             "-o", "Selection.o"], cwd)
        run([args.clang, lib / "x86_64/swiftrt.o", "Selection.o", "XCTest.o",
             "ApplePackage.o", "Security.o", "-L", lib, "-Wl,-rpath," + str(lib),
             *["-l" + library for library in libraries], "-o", "selection"], cwd)
        run([cwd / "selection"], cwd)

if __name__ == "__main__":
    main()
