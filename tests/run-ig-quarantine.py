#!/usr/bin/env python3
"""Compile actual production Swift helpers, Linux renameat2 fixtures or Darwin RENAME_EXCL."""
import os
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
local = '/home/kit/swift62-mirsa-qa/usr/bin/swiftc'
compiler = os.environ.get('SWIFTC', local if Path(local).exists() else 'swiftc')
with tempfile.TemporaryDirectory(prefix='mirsa-igq-build-') as tmp:
    exe = str(Path(tmp) / 'quarantine-tests')
    subprocess.run([compiler, '-warnings-as-errors', '-D', 'MIRSA_IGQ_TESTING',
                    str(root / 'ios-app/Apps/MirsaIGQuarantine.swift'),
                    str(root / 'tests/MirsaIGQuarantineTests.swift'), '-o', exe], check=True)
    subprocess.run([exe], check=True)
print('LIMIT native Darwin compilation and device integration are separate gates')
