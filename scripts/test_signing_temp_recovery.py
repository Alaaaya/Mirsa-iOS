#!/usr/bin/env python3
"""Portable execution of production workspace recovery with a pinned-root dependency shim.
Does not replace Apple-hosted XCTest or the real container-validation security tests.
"""
import os
from pathlib import Path
import subprocess
import tempfile

repo = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="mirsa-temp-recovery-") as work:
    root = Path(work)
    root.chmod(0o777)  # Optional containerized Swift runner may use a different UID.
    source = r'''
import Foundation
enum IPAEditorService {
    static func run(_ command: String, input: URL) throws {}
}
enum MirsaContainerCleanup {
    static let base = URL(fileURLWithPath: CommandLine.arguments[1])
    static var processStart = Date()
    static func hostRoot(_ kind: Int32) -> URL? { base }
    static func canonicalDarwinPath(_ u: URL) -> String { u.standardizedFileURL.path }
    static func canonicalHostContainerURL(_ u: URL) -> URL { u.standardizedFileURL }
    static func hostPathValid(_ u: URL) -> Bool {
        u.path.hasPrefix(base.path + "/") &&
        u.resolvingSymlinksInPath().path == u.standardizedFileURL.path &&
        FileManager.default.fileExists(atPath: u.path)
    }
    enum Scope { case temporary, caches }
    struct Result { var bytes: Int64 = 0; var removed = 0; var isPartial = false }
    static func scan(root: URL, scope: Scope, delete: Bool, cutoff: Date,
                     protectedPaths: Set<String>, now: Date,
                     maxEntries: Int?, deadline: Date?) -> Result {
        fatalError("Launch recovery must never scan legacy tmp or caches")
    }
}
'''
    source += (repo / "ios-app/Apps/MirsaManagedTmp.swift").read_text()
    source += r'''
let fm = FileManager.default
let root = MirsaManagedTmp.root
try fm.createDirectory(at: root, withIntermediateDirectories: true)
let stale = root.appendingPathComponent("sign-previous-process")
try fm.createDirectory(at: stale, withIntermediateDirectories: false)
try Data(count: 1024).write(to: stale.appendingPathComponent("partial.ipa"))
let live = try MirsaManagedTmp.begin("sign")
let served = try MirsaManagedTmp.begin("signed-export")
let now = Date().addingTimeInterval(1)
MirsaManagedTmp.markServed(served, until: now.addingTimeInterval(600))
let precious = MirsaContainerCleanup.base.appendingPathComponent("Projects")
try fm.createDirectory(at: precious, withIntermediateDirectories: false)
let original = precious.appendingPathComponent("original.ipa")
try Data("keep".utf8).write(to: original)
try fm.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: precious)
precondition(MirsaManagedTmp.recoverInterruptedWork(now: now) == 1)
precondition(!fm.fileExists(atPath: stale.path))
precondition(fm.fileExists(atPath: live.path))
precondition(fm.fileExists(atPath: served.path))
precondition(try Data(contentsOf: original) == Data("keep".utf8))
precondition(MirsaManagedTmp.recoverInterruptedWork(now: now) == 0)
MirsaManagedTmp.end(live)
precondition(!fm.fileExists(atPath: live.path))
MirsaManagedTmp.end(served)
precondition(!fm.fileExists(atPath: served.path))
// Return fixture directory ownership permissions to the invoking test runner.
for directory in [precious, root] {
    try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: directory.path)
}
print("PASS production recovery removes recent stale work, protects live/served work and outside Projects, skips legacy scans, and ends terminal work")
'''
    # Swift precondition takes a nonthrowing autoclosure.
    source = source.replace('precondition(try Data(contentsOf: original) == Data("keep".utf8))',
                            'let kept = try Data(contentsOf: original); precondition(kept == Data("keep".utf8))')
    (root / "main.swift").write_text(source)
    exe = str(root / "recovery")
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5",
                    str(root / "main.swift"), "-o", exe], check=True)
    subprocess.run([exe, str(root)], check=True)
