#!/usr/bin/env python3
"""Compile the production bridge method against its actual C header and mock transport."""
import os, subprocess, tempfile
from pathlib import Path
r = Path(__file__).resolve().parents[1]
text = (r/'ios-app/Apps/SideloadService.swift').read_text()
a = text.index('    static func install(appPath:')
b = text.index('    /// Installs an ALREADY SIGNED', a)
method = text[a:b]
source = """
import Foundation
import AirliftFFI
enum SideloadError: Error { case message(String); case renewalForegroundRequired }
// Only native transport/lifecycle are mocked. The complete production install method is unchanged.
final class RenewalOperation {
    let id: UInt64 = 7
    var journalPath: String? = "/mock-journal"
    var cancelled = false
    func check() throws { if cancelled { throw CancellationError() } }
    static let unknownMessage = "Unknown native result"
    static func nativeError(_ message: String) -> Error { SideloadError.message(message) }
}
enum MirsaDiagnosticPrivacy { static func line(_ s: String) -> String { s } }
enum InstallErrorText { static func sanitize(_ s: String, arabic: Bool) -> String { s } }
enum L { static let isArabic = false }
class Stream { func line(_ s: String) -> String { s } }
enum AppViewModel { static var sharedLogSink: ((String) -> Void)? }
class SideloadService {
static let diagnosticStream = Stream()
static func pairingPath() -> String { "/actual-pairing" }
static func take(_ p: UnsafeMutablePointer<CChar>?) -> String? {
    guard let p else { return nil }; defer { free(p) }; return String(cString: p)
}
static func json(_ s: String?) -> [String: Any] { ["route": s ?? ""] }
final class ProgressBox { let f: (Double, String) -> Void; init(_ f: @escaping (Double, String) -> Void) { self.f = f } }
""" + method + """
}
let generic = try SideloadService.install(appPath: "/copy.app") { _, _ in }
precondition(generic["route"] as? String == "legacy")
for intent in ["updateInstall", "freshInstall", "setupInstall45"] {
    let result = try SideloadService.install(appPath: "/copy.app", explicitIntent: intent) { _, _ in }
    precondition(result["route"] as? String == intent)
}
var rejected = false
do { _ = try SideloadService.install(appPath: "/copy.app", explicitIntent: "unknown") { _, _ in } }
catch { rejected = true }
precondition(rejected)
let controlled = RenewalOperation()
let renewed = try SideloadService.install(appPath: "/copy.app", renewal: controlled) { _, _ in }
precondition(renewed["route"] as? String == "controlled")
var mixedRejected = false
do { _ = try SideloadService.install(appPath: "/copy.app", explicitIntent: "freshInstall", renewal: controlled) { _, _ in } }
catch { mixedRejected = true }
precondition(mixedRejected)
controlled.journalPath = nil
var missingJournalRejected = false
do { _ = try SideloadService.install(appPath: "/copy.app", renewal: controlled) { _, _ in } }
catch { missingJournalRejected = true }
precondition(missingJournalRejected)
controlled.cancelled = true
var cancelledRejected = false
do { _ = try SideloadService.install(appPath: "/copy.app", renewal: controlled) { _, _ in } }
catch is CancellationError { cancelledRejected = true }
precondition(cancelledRejected)
print("PASS exact production Swift install method, actual C header ABI: legacy generic, explicit update/fresh/Setup lookup route, unknown blocked")
"""
with tempfile.TemporaryDirectory() as d:
    d = Path(d)
    (d/'airlift.h').write_bytes((r/'rust-core/include/airlift.h').read_bytes())
    (d/'module.modulemap').write_text('module AirliftFFI { header "airlift.h" export * }')
    (d/'stub.c').write_text(r"""
#include "airlift.h"
#include <stdlib.h>
#include <string.h>
int32_t al_sl_renewal_set_journal(uint64_t id, const char *path, char **out, char **err) {
    if (id != 7 || strcmp(path, "/mock-journal")) abort();
    *out = strdup("{}"); return 0;
}
int32_t al_sl_renewal_install(uint64_t id, const char *p, const char *a, const char *n, ALProgressCb cb, ALLogCallback log, void *ctx, char **out, char **err) {
    if (id != 7) abort();
    *out = strdup("controlled"); return 0;
}
int32_t al_sl_install(const char *p, const char *a, const char *n, ALProgressCb cb, ALLogCallback log, void *ctx, char **out, char **err) {
    *out = strdup("legacy"); return 0;
}
int32_t al_sl_install_intent43(const char *p, const char *a, const char *n, const char *intent, ALProgressCb cb, ALLogCallback log, void *ctx, char **out, char **err) {
    *out = strdup(intent); return 0;
}
""")
    (d/'main.swift').write_text(source)
    subprocess.run(['cc', '-c', str(d/'stub.c'), '-o', str(d/'stub.o')],check=True)
    subprocess.run([os.environ.get('SWIFTC','swiftc'), '-swift-version','5','-I',str(d),str(d/'main.swift'),str(d/'stub.o'),'-o',str(d/'test')],check=True)
    subprocess.run([str(d/'test')],check=True)
