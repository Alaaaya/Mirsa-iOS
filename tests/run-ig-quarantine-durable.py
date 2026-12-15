#!/usr/bin/env python3
"""Production helper + retained legacy fixtures + durable fresh-helper fixtures.
Linux uses an explicitly test-only in-memory exact-byte trust store. macOS uses
real Security/CryptoKit and requires a trusted host anchor shim in native gates.
No claim of native Keychain or true process-restart proof on Linux.
"""
import os
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
local = '/home/kit/swift62-mirsa-qa/usr/bin/swiftc'
compiler = os.environ.get('SWIFTC', local if Path(local).exists() else 'swiftc')
with tempfile.TemporaryDirectory(prefix='mirsa-igq-durable-') as tmp:
    legacy = Path(tmp) / 'Legacy.swift'
    legacy.write_text((root / 'tests/MirsaIGQuarantineTests.swift').read_text()
                      .replace('@main struct QuarantineTests', 'struct QuarantineTests')
                      .replace('static func main()', 'static func legacyMain()'))
    exe = str(Path(tmp) / 'durable-tests')
    subprocess.run([compiler, '-warnings-as-errors', '-D', 'MIRSA_IGQ_TESTING',
                    str(root / 'ios-app/Apps/MirsaIGQuarantine.swift'),
                    str(legacy), str(root / 'tests/MirsaIGQuarantineDurableTests.swift'),
                    '-o', exe], check=True)
    subprocess.run([exe], check=True)
