#!/usr/bin/env python3
"""Type-check extracted production Swift FFI calls against the actual C header.
Platform UI/error helpers are mocked. No native linking, Apple SDK or device proof.
"""
from pathlib import Path
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
source = (ROOT / 'ios-app/Apps/SideloadService.swift').read_text()

def section(first, last):
    return source.split(first, 1)[1].split(last, 1)[0]

operation = 'final class RenewalOperation:' + section('final class RenewalOperation:', '\n/// Thin, thread-safe wrapper')
helpers = '    private static func take(' + section('    private static func take(', '    static var isLoggedIn:')
login = '    static func renewalSessionActive(' + section('    static func renewalSessionActive(', '    static func logout()')
install = '    final class ProgressBox ' + section('    final class ProgressBox ', '    /// Installs an ALREADY SIGNED')
seams = r'''
import Foundation
struct DeviceConnectionFailure {
    init?(_ text: String) { return nil }
    func message(arabic: Bool) -> String { "mock" }
}
enum L { static let isArabic = false; static func t(_ key: String) -> String { key } }
enum InstallErrorText { static func sanitize(_ text: String, arabic: Bool) -> String { text } }
enum MirsaDiagnosticPrivacy {
    final class Stream { func line(_ text: String) -> String { text } }
    static func line(_ text: String) -> String { text }
}
final class PromptBridge {
    static let shared = PromptBridge()
    func ask(_ text: String) -> String? { nil }
}
@MainActor enum PairingController { static func pairingFilePath() -> String { "mock-only" } }
@MainActor final class AppViewModel { static var sharedLogSink: ((String) -> Void)? }
'''
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / 'Bridge.swift'
    path.write_text(seams + operation + '\nenum SideloadService {\n'
                    + 'private static let diagnosticStream = MirsaDiagnosticPrivacy.Stream()\n'
                    + helpers + login + install + '\n}\n')
    subprocess.run([os.environ.get('SWIFTC', 'swiftc'), '-swift-version', '5', '-typecheck',
                    '-import-objc-header', str(ROOT / 'rust-core/include/airlift.h'), str(path)], check=True)
print('PASS production operation, error categories, controlled session/login/install and legacy fallback calls type-check against actual airlift.h')
print('LIMIT platform helper mocks, no Apple SDK type-check, Rust ABI linkage or device execution')
