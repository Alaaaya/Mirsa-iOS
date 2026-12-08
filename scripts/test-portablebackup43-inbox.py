#!/usr/bin/env python3
"""Compile and execute production persistent inbox operations without UI mocks."""
import os, pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[1]
source = '\n'.join((root/('ios-app/Apps/'+name)).read_text() for name in ['PortableBackup43Core.swift','PortableBackup43Inbox.swift'])
# Platform regression: data protection must fail closed on every iOS-family target,
# while macOS keeps backup exclusion without attempting unsupported protection attributes.
inbox = (root/'ios-app/Apps/PortableBackup43Inbox.swift').read_text()
protect = inbox.split('    static func protect(_ directory: URL) throws {', 1)[1]
guard = '#if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)'
assert guard in protect
protection, exclusion = protect.split(guard, 1)[1].split('#endif', 1)
assert protection.count('try fm.setAttributes([.protectionKey: FileProtectionType.complete]') == 2
assert 'for case let url as URL in walker' in protection
assert 'else { throw PortableBackup43.Failure.invalid }' in protection
assert 'try?' not in protection and 'catch' not in protection
assert '.protectionKey' not in exclusion
assert '#if !os(Linux)' in exclusion
assert 'values.isExcludedFromBackup = true' in exclusion
assert 'try url.setResourceValues(values)' in exclusion
print('PASS platform guards preserve recursive throwing iOS protection and macOS backup exclusion')
tests = r'''
func digest(_ file: URL) throws -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl"); p.arguments = ["dgst", "-sha256", file.path]
    let output = Pipe(); p.standardOutput = output; try p.run()
    let data = output.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); precondition(p.terminationStatus == 0)
    return String(data: data, encoding: .utf8)!.split(separator: " ").last!.trimmingCharacters(in: .whitespacesAndNewlines)
}
if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "probe" {
    let pending = try PortableBackup43Inbox.pending(in: URL(fileURLWithPath: CommandLine.arguments[2]), digest: digest)
    precondition(pending.count == 25); print("PASS fresh process read 25 pending files"); exit(0)
}
var count = 0
func require(_ condition: @autoclosure () throws -> Bool) rethrows { let answer = try condition(); precondition(answer); count += 1 }
func fails(_ body: () throws -> Void) { do { try body(); fatalError("unexpected acceptance") } catch { count += 1 } }
let fm = FileManager.default, temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("inbox43-tests-" + UUID().uuidString)
try fm.createDirectory(at: temp, withIntermediateDirectories: false); defer { try? fm.removeItem(at: temp) }
let group = temp.appendingPathComponent("group"), inputs = temp.appendingPathComponent("inputs")
try fm.createDirectory(at: group, withIntermediateDirectories: false); try fm.createDirectory(at: inputs, withIntermediateDirectories: false)
var sources: [URL] = []
for i in 0..<25 { let file = inputs.appendingPathComponent("\(i).ipa"); try Data("file-\(i)".utf8).write(to: file); sources.append(file) }
let id = try PortableBackup43Inbox.enqueue(sources, in: group, digest: digest)
let pending = try PortableBackup43Inbox.pending(in: group, digest: digest)
require(pending.count == 25); require(Set(pending.map(\.id)).count == 25)
require(pending.allSatisfy { $0.batchID == id })
let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["probe", group.path]; try child.run(); child.waitUntilExit(); require(child.terminationStatus == 0)
try require(PortableBackup43Inbox.pending(in: group, digest: digest).map(\.id) == pending.map(\.id))
fails { _ = try PortableBackup43Inbox.enqueue(sources + [sources[0]], in: group, digest: digest) }
fails { _ = try PortableBackup43Inbox.enqueue([], in: group, digest: digest) }
try PortableBackup43Inbox.acknowledge(batchID: id, itemID: pending[0].id, in: group)
try require(PortableBackup43Inbox.pending(in: group, digest: digest).count == 24)
try PortableBackup43Inbox.acknowledge(batchID: id, itemID: pending[0].id, in: group)
try require(PortableBackup43Inbox.pending(in: group, digest: digest).count == 24)
// Duplicated display names retain distinct UUID-backed files, never overwrite each other.
let duplicateID = try PortableBackup43Inbox.enqueue([sources[0], sources[0]], in: group, digest: digest)
let duplicates = try PortableBackup43Inbox.pending(in: group, digest: digest).filter { $0.batchID == duplicateID }
require(duplicates.count == 2 && duplicates[0].url != duplicates[1].url)
// Unknown executable formats are not handed to any implicit fallback importer.
let bad = inputs.appendingPathComponent("bad.exe"); try Data([1]).write(to: bad)
fails { _ = try PortableBackup43Inbox.enqueue([sources[0], bad], in: group, digest: digest) }
let inbox = try PortableBackup43Inbox.root(in: group)
try require(!fm.contentsOfDirectory(atPath: inbox.path).contains(where: { $0.hasPrefix("partial-") }))
// Malformed relative storage names and hashes are rejected before file reads.
let manifestURL = duplicates[0].url.deletingLastPathComponent().appendingPathComponent("manifest.json")
let original = try Data(contentsOf: manifestURL)
var object = try JSONSerialization.jsonObject(with: original) as! [String: Any]
var files = object["files"] as! [[String: Any]]; files[0]["storageName"] = "../escape.ipa"; object["files"] = files
try JSONSerialization.data(withJSONObject: object).write(to: manifestURL, options: .atomic)
fails { _ = try PortableBackup43Inbox.pending(in: group, digest: digest) }
try original.write(to: manifestURL, options: .atomic)
try Data("tampered".utf8).write(to: duplicates[0].url)
fails { _ = try PortableBackup43Inbox.pending(in: group, digest: digest) }
// Test failed/cancelled batches leave no committed subset.
let link = inputs.appendingPathComponent("link.ipa"); try fm.createSymbolicLink(at: link, withDestinationURL: sources[0])
fails { _ = try PortableBackup43Inbox.enqueue([sources[0], link], in: group, digest: digest) }
try require(!fm.contentsOfDirectory(atPath: inbox.path).contains(where: { $0.hasPrefix("partial-") }))
// Each individual input is bounded before streaming or allocating its contents.
let sparse = inputs.appendingPathComponent("huge.ipa"); fm.createFile(atPath: sparse.path, contents: nil)
let handle = try FileHandle(forWritingTo: sparse); try handle.truncate(atOffset: UInt64(PortableBackup43Inbox.maxFile + 1)); try handle.close()
fails { _ = try PortableBackup43Inbox.enqueue([sparse], in: group, digest: digest) }
// Cancellation wins before publication, or publication wins and cancellation reports it truthfully.
let fence = PortableBackup43Inbox.CommitFence(); require(fence.cancel())
fails { _ = try PortableBackup43Inbox.enqueue([sources[0]], in: group, digest: digest, fence: fence) }
let winning = PortableBackup43Inbox.CommitFence()
_ = try PortableBackup43Inbox.enqueue([sources[1]], in: group, digest: digest, fence: winning)
require(!winning.cancel())
// The lock proves crashed partials have no owner. Acknowledgement orphans are reclaimed too.
for i in 0..<8 { try fm.createDirectory(at: inbox.appendingPathComponent("partial-\(i)"), withIntermediateDirectories:false) }
_ = try PortableBackup43Inbox.enqueue([sources[2]], in: group, digest: digest)
try require(!fm.contentsOfDirectory(atPath:inbox.path).contains { $0.hasPrefix("partial-") })
let healthyScan = try PortableBackup43Inbox.scan(in:group,digest:digest)
require(!healthyScan.pending.isEmpty && healthyScan.rejected.count == 1)
try PortableBackup43Inbox.discardBatch(healthyScan.rejected[0].id,in:group)
try require(PortableBackup43Inbox.scan(in:group,digest:digest).rejected.isEmpty)
print("PASS \(count) production share inbox checks")
'''
with tempfile.TemporaryDirectory(prefix='inbox43-driver-') as temp:
    main = pathlib.Path(temp)/'main.swift'; binary = pathlib.Path(temp)/'test'
    main.write_text(source+'\n'+tests)
    subprocess.run([os.environ.get('SWIFTC', 'swiftc'), '-swift-version', '5', str(main), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
