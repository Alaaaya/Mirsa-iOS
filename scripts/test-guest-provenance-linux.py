#!/usr/bin/env python3
"""Run actual diagnostic Swift helpers + real ZIPFoundation 0.9.21 on Linux.
CryptoKit ONLY is substituted with an OpenSSL-backed fixture shim.
This verifies IO/privacy behavior, not hostile-ZIP crash resistance or iOS compilation.

Example (from repository root):
python3 scripts/test-guest-provenance-linux.py \
  --swift-root /home/kit/swift62-mirsa-qa/usr \
  --zip-source /tmp/guest-archive-qa/ZIPFoundation

Obtain the dependency separately if absent:
git clone --depth 1 --branch 0.9.21 https://github.com/weichsel/ZIPFoundation.git /tmp/guest-archive-qa/ZIPFoundation
"""
import argparse
import glob
import os
from pathlib import Path
import re
import subprocess
import tempfile

PIN = "e7048f0569f0ba37df26f8357f560b9d25e9a284"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--swift-root", type=Path, required=True)
parser.add_argument("--zip-source", type=Path, required=True)
args = parser.parse_args()
repo = Path(__file__).resolve().parents[1]
zip_source = args.zip_source.resolve()
swift = args.swift_root.resolve() / "bin"

def run(command, **kwargs):
    subprocess.run([str(x) for x in command], check=True, timeout=180, **kwargs)

actual = subprocess.check_output(["git", "-C", str(zip_source), "rev-parse", "HEAD"], text=True).strip()
if actual != PIN:
    raise SystemExit("ZIPFoundation checkout must be exact 0.9.21 " + PIN)
run([swift / "swift", "build", "-c", "debug", "-j", "2"], cwd=zip_source)
production_files = [repo / "ios-app/Apps/GuestProvenanceDiagnostic.swift",
                    repo / "ios-app/Apps/GuestArchiveProvenance.swift"]
test_files = [repo / "tests/GuestProvenanceDiagnosticTests.swift",
              repo / "tests/GuestArchiveProvenanceTests.swift"]
run([swift / "swift-frontend", "-parse", *production_files, *test_files])
shim = r"""
// Fixture-only compatibility implementation. Production keeps import CryptoKit.
// Fixture inputs are small; this shim accumulates data, production CryptoKit streams.
struct SHA256 {
    var bytes = Data()
    mutating func update(data: Data) { bytes.append(data) }
    func finalize() -> [UInt8] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        p.arguments = ["dgst", "-sha256", "-binary"]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        try! p.run()
        input.fileHandleForWriting.write(bytes)
        try! input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        precondition(p.terminationStatus == 0)
        return Array(result)
    }
}
"""
with tempfile.TemporaryDirectory(prefix="guest-provenance-tests-") as temp:
    work = Path(temp)
    production = work / "Production.swift"
    production.write_text("\n".join(p.read_text().replace("import CryptoKit", "") for p in production_files) + shim)
    source = ""
    suites = []
    count = 0
    for path in test_files:
        text = path.read_text().replace("@testable import Mirsa", "")
        source += text + "\n"
        classname = re.search(r"final class (\w+): XCTestCase", text).group(1)
        names = re.findall(r"    func (test\w+)\(", text)
        count += len(names)
        suites.append("testCase([" + ",".join('("' + n + '",' + classname + "." + n + ")" for n in names) + "])")
    (work / "main.swift").write_text(source + "\nXCTMain([" + ",".join(suites) + "])\n")
    build = zip_source / ".build/debug"
    objects = sorted(glob.glob(str(build / "ZIPFoundation.build/*.o")))
    if not objects:
        raise SystemExit("ZIPFoundation build objects missing")
    flags = ["-I", build / "Modules", "-I", zip_source / "Sources/CZLib"]
    run([swift / "swiftc", "-typecheck", *flags, production])
    run([swift / "swiftc", *flags, production, work / "main.swift", *objects,
         "-lz", "-o", work / "fixtures"])
    run([work / "fixtures"])
    print(f"PASS {count} executable fixtures using real ZIPFoundation 0.9.21 and OpenSSL CryptoKit-only shim")
    print("NOT VERIFIED: native iOS typecheck, Darwin FD aliases, hostile-ZIP parser trap/stall resistance")
