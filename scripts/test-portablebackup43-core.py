#!/usr/bin/env python3
"""Run real portable container parsing, I/O, integrity and rollback functions."""
import os, pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[1]
core = (root/'ios-app/Apps/PortableBackup43Core.swift').read_text()
tests = r'''
if CommandLine.arguments.count == 6 && CommandLine.arguments[1] == "interrupt" {
    try PortableBackup43.restore(from: URL(fileURLWithPath:CommandLine.arguments[2]),
        roots:[.workspaces:URL(fileURLWithPath:CommandLine.arguments[3]), .lists:URL(fileURLWithPath:CommandLine.arguments[4])],
        digest:digest, transactionRoot:URL(fileURLWithPath:CommandLine.arguments[5]), beforeSwap:{ index in if index == 1 { _exit(73) } })
    fatalError("did not interrupt")
}
if CommandLine.arguments.count == 6 && CommandLine.arguments[1] == "recover-interrupt" {
    try PortableBackup43.recoverTransactions(roots:[.workspaces:URL(fileURLWithPath:CommandLine.arguments[2]), .lists:URL(fileURLWithPath:CommandLine.arguments[3])],
        transactionRoot:URL(fileURLWithPath:CommandLine.arguments[4]), afterRecoveryStep:{ step in if step == CommandLine.arguments[5] { _exit(74) } })
    fatalError("did not interrupt recovery")
}
if CommandLine.arguments.count == 6 && CommandLine.arguments[1] == "commit-interrupt" {
    try PortableBackup43.restore(from:URL(fileURLWithPath:CommandLine.arguments[2]),roots:[.workspaces:URL(fileURLWithPath:CommandLine.arguments[3]), .lists:URL(fileURLWithPath:CommandLine.arguments[4])],
        digest:digest,transactionRoot:URL(fileURLWithPath:CommandLine.arguments[5]),afterCommit:{ _exit(75) })
    fatalError("did not interrupt commit")
}
func checkpoint(_ name: String) { FileHandle.standardError.write(Data(("CHECKPOINT portable43 " + name + "\n").utf8)) }
var checks = 0
func require(_ value: @autoclosure () throws -> Bool, line: Int = #line) rethrows { let answer = try value(); if !answer { fatalError("failed check at line \(line)") }; checks += 1 }
func fails(_ body: () throws -> Void) { do { try body(); fatalError("accepted invalid input") } catch { checks += 1 } }
func digest(_ data: Data) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
    p.arguments = ["dgst", "-sha256"]
    let input = Pipe(), output = Pipe(); p.standardInput = input; p.standardOutput = output
    try! p.run(); input.fileHandleForWriting.write(data); try! input.fileHandleForWriting.close()
    let answer = output.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); precondition(p.terminationStatus == 0)
    return String(data: answer, encoding: .utf8)!.split(separator: " ").last!.trimmingCharacters(in: .whitespacesAndNewlines)
}
let fm = FileManager.default
let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("portable43-tests-" + UUID().uuidString)
try fm.createDirectory(at: base, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: base) }
func directory(_ name: String) throws -> URL { let u = base.appendingPathComponent(name); try fm.createDirectory(at: u, withIntermediateDirectories: true); return u }
func put(_ root: URL, _ path: String, _ data: Data) throws { let u = root.appendingPathComponent(path); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try data.write(to: u) }
let source = try directory("source"), target = try directory("target"), second = try directory("second"), secondTarget = try directory("second-target")
try put(source, "nested/file.txt", Data("original".utf8)); try put(source, "credentials.json", Data("never export".utf8))
try put(source, "key.p12", Data([1,2,3])); try put(second, "list.json", Data("[]".utf8))
try put(target, "nested/file.txt", Data("old".utf8)); try put(target, "unrelated.txt", Data("preserve".utf8))
try put(secondTarget, "list.json", Data("old-list".utf8))
try put(second, "library.json", Data("[]".utf8))
let backup = base.appendingPathComponent("test.mirsabackup")
checkpoint("initial export begin")
try PortableBackup43.export(roots: [.workspaces: source, .lists: second], to: backup, digest: digest)
checkpoint("initial export end")
checkpoint("inspect begin")
let inspected = try PortableBackup43.inspect(from: backup, digest: digest)
require(inspected.indexes[.lists] == Data("[]".utf8))
require(inspected.indexes[.staged] == nil)
require(inspected.manifest.entries.contains { $0.section == .workspaces && $0.path == "nested/file.txt" })
checkpoint("initial restore begin")
try PortableBackup43.restore(from: backup, roots: [.workspaces: target, .lists: secondTarget], digest: digest)
checkpoint("initial restore end")
try require(Data(contentsOf: target.appendingPathComponent("nested/file.txt")) == Data("original".utf8))
try require(Data(contentsOf: target.appendingPathComponent("unrelated.txt")) == Data("preserve".utf8))
require(!fm.fileExists(atPath: target.appendingPathComponent("key.p12").path))
require(!fm.fileExists(atPath: target.appendingPathComponent("credentials.json").path))
try require(Data(contentsOf: secondTarget.appendingPathComponent("list.json")) == Data("[]".utf8))
fails { try PortableBackup43.export(roots: [.workspaces: source], to: backup, digest: digest) }
for bad in ["../x", "/absolute", "a/../../x", "a\\b", "a//b", ".hidden", "a/./b", "x\0y", "a:b", "a/..", "e\u{301}.txt"] {
    require(!PortableBackup43.safePath(bad))
}
for bad in ["p.p12", "private-key.json", "pairing/device.plist", "keychain.db", "auth-token.txt", "key.pem", "Certificates/x"] { require(!PortableBackup43.permitted(bad)) }
// Hash mutation, truncation and trailing bytes fail without changing either root.
let valid = try Data(contentsOf: backup)
for mutate in 0..<3 {
    var bad = valid
    if mutate == 0 { bad[bad.count - 1] ^= 1 }
    if mutate == 1 { bad.removeLast() }
    if mutate == 2 { bad.append(0) }
    let file = base.appendingPathComponent("bad\(mutate)"); try bad.write(to: file)
    fails { _ = try PortableBackup43.inspect(from: file, digest: digest) }
    fails { try PortableBackup43.restore(from: file, roots: [.workspaces: target, .lists: secondTarget], digest: digest) }
    try require(Data(contentsOf: target.appendingPathComponent("nested/file.txt")) == Data("original".utf8))
}
let h = String(repeating: "0", count: 64)
func entry(_ path: String, _ size: Int = 0) -> PortableBackup43.Entry { .init(section: .files, path: path, size: size, sha256: h) }
for entries in [[entry("A"), entry("a")], [entry("a"), entry("a/b")], [entry("../escape")], [entry("key.p12")], [entry("big", PortableBackup43.maxFile + 1)], [entry("neg", -1)]] {
    fails { try PortableBackup43.validate(.init(version: 1, entries: entries)) }
}
fails { try PortableBackup43.validate(.init(version: 2, entries: [])) }
fails { try PortableBackup43.validate(.init(version: 1, entries: [.init(section: .files, path: "ok", size: 0, sha256: "wrong")])) }
fails { try PortableBackup43.validate(.init(version: 1, entries: (0..<5).map { entry("\($0)", PortableBackup43.maxFile) })) }
fails { try PortableBackup43.validate(.init(version: 1, entries: (0...PortableBackup43.maxEntries).map { entry("\($0)") })) }
checkpoint("parser and integrity completed")
// Root escape through symlinks, including an ancestor, never reaches external content.
let outside = try directory("outside"); try put(outside, "outside.txt", Data("outside".utf8))
try fm.createSymbolicLink(at: source.appendingPathComponent("escape"), withDestinationURL: outside)
fails { try PortableBackup43.export(roots: [.workspaces: source], to: base.appendingPathComponent("link-backup"), digest: digest) }
fails { _ = try PortableBackup43.regularData(source.appendingPathComponent("escape/outside.txt")) }
try fm.removeItem(at: source.appendingPathComponent("escape"))
try fm.createSymbolicLink(at: target.appendingPathComponent("escape"), withDestinationURL: outside)
fails { try PortableBackup43.restore(from: backup, roots: [.workspaces: target], digest: digest) }
try fm.removeItem(at: target.appendingPathComponent("escape"))
try fm.linkItem(at: source.appendingPathComponent("nested/file.txt"), to: source.appendingPathComponent("hardlink"))
fails { try PortableBackup43.export(roots: [.workspaces: source], to: base.appendingPathComponent("hardlink-backup"), digest: digest) }
try fm.removeItem(at: source.appendingPathComponent("hardlink"))
// Journal roots may not hide a link or an ancestor link by canonicalizing it.
let journalOutside = try directory("journal-outside")
let journalLink = base.appendingPathComponent("journal-link")
try fm.createSymbolicLink(at: journalLink, withDestinationURL: journalOutside)
fails { _ = try PortableBackup43.transactionBase(journalLink) }
fails { _ = try PortableBackup43.transactionBase(journalLink.appendingPathComponent("nested")) }
require(!fm.fileExists(atPath: journalOutside.appendingPathComponent("nested").path))
checkpoint("symlink and journal checks completed")
// Roll back every earlier root if a later root cannot be installed.
try put(target, "nested/file.txt", Data("before-rollback".utf8)); try put(secondTarget, "list.json", Data("before-list".utf8))
fails { try PortableBackup43.restore(from: backup, roots: [.workspaces: target, .lists: secondTarget], digest: digest, beforeSwap: { if $0 == 1 { throw PortableBackup43.Failure.invalid } }) }
try require(Data(contentsOf: target.appendingPathComponent("nested/file.txt")) == Data("before-rollback".utf8))
try require(Data(contentsOf: secondTarget.appendingPathComponent("list.json")) == Data("before-list".utf8))
fails { try PortableBackup43.restore(from: backup, roots: [.workspaces: target], digest: digest, validateStaged: { _, _ in throw PortableBackup43.Failure.invalid }) }
try require(Data(contentsOf: target.appendingPathComponent("nested/file.txt")) == Data("before-rollback".utf8))
fails { try PortableBackup43.restore(from: backup, roots: [.workspaces: target, .lists: target], digest: digest) }
// Bounded parser rejects huge declared manifest lengths before allocation.
let huge = base.appendingPathComponent("huge"); try (PortableBackup43.magic + Data([255,255,255,255])).write(to: huge)
fails { try PortableBackup43.restore(from: huge, roots: [.workspaces: target], digest: digest) }
checkpoint("rollback completed; crash recovery begin")
// Terminate a fresh process after its first live-root swap. Recover before native stores reopen.
let recoveryA = try directory("recovery-a"), recoveryB = try directory("recovery-b"), transactions = try directory("transactions")
try put(recoveryA,"old-a.txt",Data("old-a".utf8));try put(recoveryB,"list.json",Data("old-b".utf8))
let child=Process();child.executableURL=URL(fileURLWithPath:CommandLine.arguments[0])
child.arguments=["interrupt",backup.path,recoveryA.path,recoveryB.path,transactions.path]
try child.run();child.waitUntilExit();require(child.terminationStatus == 73)
try PortableBackup43.recoverTransactions(roots:[.workspaces:recoveryA,.lists:recoveryB], transactionRoot:transactions)
try require(Data(contentsOf:recoveryA.appendingPathComponent("old-a.txt"))==Data("old-a".utf8))
try require(Data(contentsOf:recoveryB.appendingPathComponent("list.json"))==Data("old-b".utf8))
try require(fm.contentsOfDirectory(atPath:transactions.path).isEmpty)
try PortableBackup43.recoverTransactions(roots:[.workspaces:recoveryA,.lists:recoveryB], transactionRoot:transactions)
func terminated(_ arguments:[String], _ code:Int32) throws {
    let process=Process();process.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]);process.arguments=arguments
    try process.run();process.waitUntilExit();require(process.terminationStatus == code)
}
checkpoint("initial crash recovery completed")
for mode in ["remove-target","restore-old"] {
    checkpoint("recovery interruption " + mode)
    let a=try directory(mode+"-a"),b=try directory(mode+"-b"),tx=try directory(mode+"-tx")
    try put(a,"original.txt",Data("a".utf8));try put(b,"list.json",Data("b".utf8))
    try terminated(["interrupt",backup.path,a.path,b.path,tx.path],73)
    try terminated(["recover-interrupt",a.path,b.path,tx.path,mode],74)
    try PortableBackup43.recoverTransactions(roots:[.workspaces:a,.lists:b],transactionRoot:tx)
    try require(Data(contentsOf:a.appendingPathComponent("original.txt"))==Data("a".utf8))
    try require(Data(contentsOf:b.appendingPathComponent("list.json"))==Data("b".utf8))
    try require(fm.contentsOfDirectory(atPath:tx.path).isEmpty)
}
checkpoint("committed crash recovery begin")
let committedA=try directory("committed-a"), committedB=try directory("committed-b"), committedTX=try directory("committed-tx")
try terminated(["commit-interrupt",backup.path,committedA.path,committedB.path,committedTX.path],75)
try PortableBackup43.recoverTransactions(roots:[.workspaces:committedA,.lists:committedB],transactionRoot:committedTX)
try require(Data(contentsOf:committedA.appendingPathComponent("nested/file.txt"))==Data("original".utf8))
try require(Data(contentsOf:committedB.appendingPathComponent("list.json"))==Data("[]".utf8))
try require(fm.contentsOfDirectory(atPath:committedTX.path).isEmpty)

// The physical /private/var spelling must not be standardized back into /var.
// This executes on macOS CI and in the isolated Linux Apple-layout reproduction.
#if os(macOS) || PORTABLE43_ALIAS_LAYOUT
if ["private/var", "/private/var"].contains((try? fm.destinationOfSymbolicLink(atPath: "/var")) ?? "") {
    let physical = URL(fileURLWithPath: "/private/var/tmp/portable43-alias-" + UUID().uuidString)
    try fm.createDirectory(at: physical, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: physical) }
    let alias = URL(fileURLWithPath: String(physical.path.dropFirst("/private".count)))
    try put(physical, "nested/file.txt", Data("alias-payload".utf8))
    for spelling in [physical, alias] {
        try PortableBackup43.checkedRoot(spelling)
        try require(PortableBackup43.regularData(spelling.appendingPathComponent("nested/file.txt")) == Data("alias-payload".utf8))
        try require(PortableBackup43.walk(spelling).map { $0.0 } == ["nested/file.txt"])
        let exported = base.appendingPathComponent("alias-" + UUID().uuidString)
        try PortableBackup43.export(roots: [.files: spelling], to: exported, digest: digest)
        try require(PortableBackup43.inspect(from: exported, digest: digest).manifest.entries.map { $0.path } == ["nested/file.txt"])
        for other in [physical, alias] {
            try require(PortableBackup43.relativePath(other.appendingPathComponent("nested/file.txt"), in: spelling) == "nested/file.txt")
        }
        fails { _ = try PortableBackup43.relativePath(spelling.appendingPathExtension("outside").appendingPathComponent("x"), in: spelling) }
        fails { _ = try PortableBackup43.relativePath(outside.appendingPathComponent("outside.txt"), in: spelling) }
        let rootLink = spelling.appendingPathComponent("root-link")
        try fm.createSymbolicLink(at: rootLink, withDestinationURL: source)
        fails { try PortableBackup43.checkedRoot(rootLink) }
        fails { _ = try PortableBackup43.walk(rootLink) }
        fails { _ = try PortableBackup43.regularData(rootLink.appendingPathComponent("nested/file.txt")) }
        fails { try PortableBackup43.checkedRoot(rootLink.appendingPathComponent("nested")) }
        fails { _ = try PortableBackup43.walk(spelling) }
        try fm.removeItem(at: rootLink)
        let leaf = spelling.appendingPathComponent("leaf-link")
        try fm.createSymbolicLink(at: leaf, withDestinationURL: source.appendingPathComponent("nested/file.txt"))
        fails { _ = try PortableBackup43.regularData(leaf) }
        fails { _ = try PortableBackup43.walk(spelling) }
        try fm.removeItem(at: leaf)
    }
    checkpoint("bidirectional OS-alias boundary and link regressions completed")
}
#endif
print("PASS \(checks) production portable backup checks")
'''
with tempfile.TemporaryDirectory(prefix='portable43-driver-') as tmp:
    source = pathlib.Path(tmp)/'main.swift'; binary = pathlib.Path(tmp)/'test'
    source.write_text(core+'\n'+tests)
    if os.environ.get('SWIFT43'):
        subprocess.run([os.environ['SWIFT43'], '-swift-version', '5', '-interpret', str(source)], check=True)
    else:
        subprocess.run([os.environ.get('SWIFTC', 'swiftc'), '-swift-version', '5', str(source), '-o', str(binary)], check=True)
        subprocess.run([str(binary)], check=True)
