#!/usr/bin/env python3
"""Run actual native Codable schemas + production adapter/core, Foundation-only.
No model substitutes. SwiftUI owner files are sliced at complete type boundaries.
"""
import os, pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[1]
apps = root / "ios-app/Apps"
def declaration(file, prefix):
    source = (apps / file).read_text()
    start = source.index(prefix)
    # All selected production declarations close at column zero.
    end = source.index("\n}", start) + 2
    return source[start:end]
source = (apps / "PortableBackup43Core.swift").read_text()
source += "\n" + (apps / "PersonalLibraryApp.swift").read_text()
for file, prefix in [
    ("IPATweakLibrary.swift", "struct IPATweak:"),
    ("PersonalProjectOptions.swift", "struct PersonalProjectDraft:"),
    ("PersonalProjectOptions.swift", "struct ExistingLibraryExpectedTarget:"),
    ("PersonalProjectOptions.swift", "struct ExistingLibraryEdit:"),
    ("SigningSoundStore.swift", "struct SigningSoundReplacement:"),
    ("InjectionMethod.swift", "struct OriginalPluginReplacement:"),
]:
    source += "\n" + declaration(file, prefix)
source += "\n" + next(line for line in (apps / "PersonalProjectOptions.swift").read_text().splitlines() if line.startswith("enum PersonalGameMode:")) + "\n"
source += "\n" + (apps / "BundleFileModel.swift").read_text()
source += "\n" + (apps / "SigningTools43Entitlements.swift").read_text()
source += '\nfunc personalText(_ en: String, _ ar: String) -> String { en }\n'
# Diagnostic-only instrumentation in the generated runtime fixture. Production
# guards and thrown errors are unchanged; report the exact failing ancestor.
native_source = (apps / "PortableBackup43NativeSchema.swift").read_text()
native_source = native_source.replace(
    'guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw SchemaError.invalid("directory link/type") }',
    r'''if attrs[.type] as? FileAttributeType != .typeDirectory {
                    FileHandle.standardError.write(Data(("CHECKPOINT native-schema ensureDirectory input=" + url.path + " component=" + current.path + " type=" + String(describing: attrs[.type]) + " symlinkTarget=" + ((try? fm.destinationOfSymbolicLink(atPath: current.path)) ?? "<none>") + "\n").utf8))
                }
                guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw SchemaError.invalid("directory link/type") }''')
source += "\n" + native_source
test = r'''
typealias Native = PortableBackup43NativeSchema
typealias Core = PortableBackup43
var checks = 0
func expect(_ value: @autoclosure () throws -> Bool) rethrows {
    let ok = try value(); precondition(ok); checks += 1
}
func rejects(_ action: () throws -> Void) {
    do { try action(); fatalError("unexpected acceptance") } catch { checks += 1 }
}
let fm = FileManager.default
let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("native-schema43-" + UUID().uuidString)
try fm.createDirectory(at: base, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: base) }
func folder(_ path: String) throws -> URL {
    let result = base.appendingPathComponent(path)
    try fm.createDirectory(at: result, withIntermediateDirectories: true); return result
}
func encode<T: Encodable>(_ value: T, _ file: URL) throws {
    try JSONEncoder().encode(value).write(to: file, options: .atomic)
}
func bytes(_ value: String, _ file: URL) throws { try Data(value.utf8).write(to: file, options: .atomic) }
func digest(_ data: Data) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
    p.arguments = ["dgst", "-sha256"]
    let input = Pipe(), output = Pipe()
    p.standardInput = input; p.standardOutput = output
    try! p.run(); try! input.fileHandleForWriting.write(contentsOf: data)
    try! input.fileHandleForWriting.close()
    let result = output.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    precondition(p.terminationStatus == 0)
    return String(data: result, encoding: .utf8)!.split(separator: " ").last!.trimmingCharacters(in: .whitespacesAndNewlines)
}
let roots = try Native.trustedRoots(applicationSupport: folder("source/support"), documents: folder("source/docs"))
let p1 = UUID(), p2 = UUID(), p3 = UUID(), a1 = UUID(), a2 = UUID()
func project(_ id: UUID, _ name: String) -> PersonalLibraryApp {
    PersonalLibraryApp(id: id, name: name, bundleID: "com.example.test", version: "1", signed: false, date: Date(timeIntervalSinceReferenceDate: 123))
}
let projects = [project(p1, "Legacy"), project(p2, "Migrated"), project(p3, "Unselected")]
try encode(projects, roots[.lists]!.appendingPathComponent("library.json"))
for p in projects {
    try bytes("IPA-" + p.id.uuidString, roots[.lists]!.appendingPathComponent(p.filename))
}
let moved = roots[.workspaces]!.appendingPathComponent(p2.uuidString)
try fm.createDirectory(at: moved, withIntermediateDirectories: false)
try bytes("MIGRATED", moved.appendingPathComponent(p2.uuidString + ".ipa"))
var draft = PersonalProjectDraft(); draft.name = "Fallback legacy draft"; draft.tweakIDs = [a1]
let cid = a1.uuidString + ":Test.dylib"
draft.componentOrder = [cid]; draft.tweakTargets = [cid: "Payload/Test.app/PlugIns/Widget.appex/Widget"]
draft.injectionMethods = [cid: "shared_library"]
draft.injectionSharedTargets = [cid: try JSONEncoder().encode(["Payload/Test.app/Frameworks/Common.framework/Common", "Payload/Test.app/Test"]).base64EncodedString()]
try encode(draft, roots[.lists]!.appendingPathComponent("project-" + p2.uuidString + ".json"))
try bytes("DO NOT EXPORT", roots[.lists]!.appendingPathComponent("credentials.json"))
try bytes("DO NOT EXPORT", moved.appendingPathComponent("unrelated-user-file.txt"))
let tweaks = [
    IPATweak(id: a1, name: "Chosen", roots: ["Test.dylib"], addedAt: Date(), packageOnlyCode: true),
    IPATweak(id: a2, name: "Other", roots: ["Other.dylib"], addedAt: Date(), packageOnlyCode: true)
]
try encode(tweaks, roots[.staged]!.appendingPathComponent("index.json"))
for t in tweaks {
    let d = roots[.staged]!.appendingPathComponent(t.id.uuidString)
    try fm.createDirectory(at: d, withIntermediateDirectories: false)
    try bytes("INERT", d.appendingPathComponent(t.roots[0]))
}
let selected: Set<UUID> = [p1, p2]
let sections: Set<Core.Section> = [.lists, .workspaces, .staged]
let snapshot = try Native.snapshot(selectedProjectIDs: selected, selectedAdditionIDs: [a1],
                                  sections: sections, destination: base.appendingPathComponent("snapshot"), nativeRoots: roots)
expect(snapshot.count == 3)
#if os(macOS)
if ["private/var", "/private/var"].contains((try? fm.destinationOfSymbolicLink(atPath: "/var")) ?? "") {
    let physical = Core.systemContainerURL(base)
    let alias = URL(fileURLWithPath: String(physical.path.dropFirst("/private".count)))
    for (index, spelling) in [physical, alias].enumerated() {
        let destination = spelling.appendingPathComponent("snapshot-alias-" + String(index))
        let copy = try Native.snapshot(selectedProjectIDs: selected, selectedAdditionIDs: [a1], sections: sections,
                                       destination: destination, nativeRoots: roots)
        expect(copy.count == 3)
        try expect(try Core.regularData(copy[.lists]!.appendingPathComponent("library.json")) == Core.regularData(snapshot[.lists]!.appendingPathComponent("library.json")))
        let link = spelling.appendingPathComponent("snapshot-link-" + String(index))
        try fm.createSymbolicLink(at: link, withDestinationURL: destination)
        for bad in [link, link.appendingPathComponent("nested")] {
            rejects { _ = try Native.snapshot(selectedProjectIDs: [], selectedAdditionIDs: [], sections: [],
                                              destination: bad, nativeRoots: roots) }
        }
        expect(!fm.fileExists(atPath: destination.appendingPathComponent("nested").path))
        try fm.removeItem(at: link)
    }
}
#endif

expect(!fm.fileExists(atPath: snapshot[.lists]!.appendingPathComponent("unexpected-application-data.json").path))
try expect(try fm.contentsOfDirectory(atPath: snapshot[.lists]!.path) == ["library.json"])
expect(!fm.fileExists(atPath: snapshot[.workspaces]!.appendingPathComponent(p3.uuidString).path))
expect(!fm.fileExists(atPath: snapshot[.workspaces]!.appendingPathComponent(p2.uuidString + "/unrelated-user-file.txt").path))
try expect(try String(contentsOf: snapshot[.workspaces]!.appendingPathComponent(p2.uuidString + "/" + p2.uuidString + ".ipa"), encoding: .utf8) == "MIGRATED")
try expect(try JSONDecoder().decode(PersonalProjectDraft.self, from: Data(contentsOf: snapshot[.workspaces]!.appendingPathComponent(p2.uuidString + "/project-" + p2.uuidString + ".json"))).name == "Fallback legacy draft")
try expect(try JSONDecoder().decode([IPATweak].self, from: Data(contentsOf: snapshot[.staged]!.appendingPathComponent("index.json"))).map(\.id) == [a1])
rejects {
    _ = try Native.snapshot(selectedProjectIDs: selected, selectedAdditionIDs: [], sections: [.lists, .workspaces],
                            destination: base.appendingPathComponent("missing-refs"), nativeRoots: roots)
}
rejects {
    _ = try Native.snapshot(selectedProjectIDs: [UUID()], selectedAdditionIDs: [], sections: [.lists, .workspaces],
                            destination: base.appendingPathComponent("missing-project"), nativeRoots: roots)
}
rejects {
    _ = try Native.snapshot(selectedProjectIDs: [p1], selectedAdditionIDs: [], sections: [.lists],
                            destination: base.appendingPathComponent("unpaired"), nativeRoots: roots)
}
let archive = base.appendingPathComponent("chosen.mirsabackup")
try Core.export(roots: snapshot, to: archive, digest: digest)
let target = try Native.trustedRoots(applicationSupport: folder("target/support"), documents: folder("target/docs"))
let unrelated = project(p3, "Preserve me")
try encode([unrelated], target[.lists]!.appendingPathComponent("library.json"))
try bytes("KEEP SECRET LOCAL", target[.lists]!.appendingPathComponent("credentials.json"))
try bytes("STALE DRAFT", target[.lists]!.appendingPathComponent("project-" + p1.uuidString + ".json"))
try encode([tweaks[1]], target[.staged]!.appendingPathComponent("index.json"))
let unrelatedTweak = target[.staged]!.appendingPathComponent(a2.uuidString)
try fm.createDirectory(at: unrelatedTweak, withIntermediateDirectories: false)
try bytes("KEEP", unrelatedTweak.appendingPathComponent("Other.dylib"))
let txn = base.appendingPathComponent("transactions")
try Core.restore(from: archive, roots: target, digest: digest, validateStagedEntries: { section, directory, paths in
    try Native.validateStaged(section: section, directory: directory, incomingPaths: paths,
                              selectedProjectIDs: selected, selectedAdditionIDs: [a1], nativeRoots: target)
}, transactionRoot: txn)
let merged = try JSONDecoder().decode([PersonalLibraryApp].self, from: Data(contentsOf: target[.lists]!.appendingPathComponent("library.json")))
expect(Set(merged.map(\.id)) == [p1,p2,p3])
expect(merged.first?.id == p3)
try expect(try String(contentsOf: target[.lists]!.appendingPathComponent("credentials.json"), encoding: .utf8) == "KEEP SECRET LOCAL")
expect(!fm.fileExists(atPath: target[.lists]!.appendingPathComponent("project-" + p1.uuidString + ".json").path))
try expect(try JSONDecoder().decode([IPATweak].self, from: Data(contentsOf: target[.staged]!.appendingPathComponent("index.json"))).map(\.id) == [a2, a1])
try expect(try String(contentsOf: unrelatedTweak.appendingPathComponent("Other.dylib"), encoding: .utf8) == "KEEP")
expect(fm.fileExists(atPath: target[.workspaces]!.appendingPathComponent(p1.uuidString + "/" + p1.uuidString + ".ipa").path))
func restoreRejects(_ exportRoots: [Core.Section: URL], _ name: String,
                    ids: Set<UUID> = selected, additions: Set<UUID> = [a1]) throws {
    let bad = base.appendingPathComponent(name + ".mirsabackup")
    try Core.export(roots: exportRoots, to: bad, digest: digest)
    let before = try Data(contentsOf: target[.lists]!.appendingPathComponent("library.json"))
    rejects {
        try Core.restore(from: bad, roots: target, digest: digest, validateStagedEntries: { section, directory, paths in
            try Native.validateStaged(section: section, directory: directory, incomingPaths: paths,
                                      selectedProjectIDs: ids, selectedAdditionIDs: additions, nativeRoots: target)
        }, transactionRoot: txn)
    }
    try expect(try Data(contentsOf: target[.lists]!.appendingPathComponent("library.json")) == before)
}
try bytes("HOSTILE", snapshot[.lists]!.appendingPathComponent("unexpected-application-data.json"))
try restoreRejects(snapshot, "hostile-list-path")
try fm.removeItem(at: snapshot[.lists]!.appendingPathComponent("unexpected-application-data.json"))
try bytes("HOSTILE", snapshot[.workspaces]!.appendingPathComponent(p2.uuidString + "/arbitrary.json"))
try restoreRejects(snapshot, "hostile-workspace-path")
try fm.removeItem(at: snapshot[.workspaces]!.appendingPathComponent(p2.uuidString + "/arbitrary.json"))
try restoreRejects([.lists: snapshot[.lists]!], "unpaired-list")
try encode([projects[0], projects[0]], snapshot[.lists]!.appendingPathComponent("library.json"))
try restoreRejects(snapshot, "duplicate-index")
try encode([projects[0], projects[1]], snapshot[.lists]!.appendingPathComponent("library.json"))
try restoreRejects(snapshot, "wrong-explicit-selection", ids: [p1])
let draftFile = snapshot[.workspaces]!.appendingPathComponent(p2.uuidString + "/project-" + p2.uuidString + ".json")
draft.tweakIDs = [UUID()]
try encode(draft, draftFile)
try restoreRejects(snapshot, "unresolved-tweak")
draft.tweakIDs = [a1]; draft.bundleOverlay = BundleOverlay(ops: [.writeFile(path: "Info.plist", blob: "../outside")])
try encode(draft, draftFile)
try restoreRejects(snapshot, "unsupported-overlay")
draft.bundleOverlay = nil
draft.soundReplacements = [SigningSoundReplacement(targetPath: "sound.caf", sha256: String(repeating:"a",count:64), fileExtension:"caf")]
try encode(draft, draftFile)
try restoreRejects(snapshot, "unsupported-sound")
draft.soundReplacements = nil; draft.additionalProfileIDs = ["profile-id"]
try encode(draft, draftFile)
try restoreRejects(snapshot, "unsupported-profile")
draft.additionalProfileIDs = nil; draft.componentOrder = [a1.uuidString + ":../escape"]
try encode(draft, draftFile)
try restoreRejects(snapshot, "traversal-component")
draft.componentOrder = [a1.uuidString + ":Missing.dylib"]
try encode(draft, draftFile)
try restoreRejects(snapshot, "unresolved-component-root")
draft.componentOrder = [cid]; try encode(draft, draftFile)
// Projects can restore against existing trusted additions when staged isn't selected.
let projectOnly = base.appendingPathComponent("projects-only.mirsabackup")
try Core.export(roots: [.lists:snapshot[.lists]!, .workspaces:snapshot[.workspaces]!], to: projectOnly, digest: digest)
try Core.restore(from: projectOnly, roots: target, digest: digest, validateStagedEntries: { section, directory, paths in
    try Native.validateStaged(section: section, directory: directory, incomingPaths: paths,
                              selectedProjectIDs: selected, selectedAdditionIDs: [], nativeRoots: target)
}, transactionRoot: txn)
expect(fm.fileExists(atPath: target[.workspaces]!.appendingPathComponent(p2.uuidString + "/project-" + p2.uuidString + ".json").path))
// Selected replacement removes its stale payloads without touching another item.
let selectedTarget = target[.staged]!.appendingPathComponent(a1.uuidString)
try bytes("OLD UNDECLARED PAYLOAD", selectedTarget.appendingPathComponent("old-data.txt"))
try Core.restore(from: archive, roots: target, digest: digest, validateStagedEntries: { section, directory, paths in
    try Native.validateStaged(section: section, directory: directory, incomingPaths: paths,
                              selectedProjectIDs: selected, selectedAdditionIDs: [a1], nativeRoots: target)
}, transactionRoot: txn)
expect(!fm.fileExists(atPath: selectedTarget.appendingPathComponent("old-data.txt").path))
expect(fm.fileExists(atPath: unrelatedTweak.appendingPathComponent("Other.dylib").path))
try bytes("UNDECLARED", snapshot[.staged]!.appendingPathComponent("arbitrary.json"))
try restoreRejects(snapshot, "hostile-addition-path")
try fm.removeItem(at: snapshot[.staged]!.appendingPathComponent("arbitrary.json"))
// A selected symlink root never gets followed during snapshot.
let evil = try folder("links/support")
let docs = try folder("links/docs")
try fm.createSymbolicLink(at: evil.appendingPathComponent("MirsaPersonalApps"), withDestinationURL: roots[.lists]!)
rejects { _ = try Native.trustedRoots(applicationSupport: evil, documents: docs) }
let supportAlias = base.appendingPathComponent("support-alias")
try fm.createSymbolicLink(at: supportAlias, withDestinationURL: roots[.lists]!.deletingLastPathComponent())
rejects { _ = try Native.trustedRoots(applicationSupport: supportAlias, documents: docs) }
let docsAlias = base.appendingPathComponent("docs-alias")
try fm.createSymbolicLink(at: docsAlias, withDestinationURL: roots[.workspaces]!.deletingLastPathComponent())
rejects { _ = try Native.trustedRoots(applicationSupport: roots[.lists]!.deletingLastPathComponent(), documents: docsAlias) }
rejects { _ = try Native.trustedRoots(applicationSupport: supportAlias.appendingPathComponent("nested"), documents: docs) }
// A linked selected IPA also fails before copying bytes.
try fm.removeItem(at: roots[.lists]!.appendingPathComponent(p1.uuidString + ".ipa"))
try fm.createSymbolicLink(at: roots[.lists]!.appendingPathComponent(p1.uuidString + ".ipa"), withDestinationURL: roots[.lists]!.appendingPathComponent(p3.uuidString + ".ipa"))
rejects {
    _ = try Native.snapshot(selectedProjectIDs: [p1], selectedAdditionIDs: [], sections: [.lists,.workspaces],
                            destination: base.appendingPathComponent("linked-ipa"), nativeRoots: roots)
}
let noNativeRoots: [Core.Section:URL] = [:]
let empty = try Native.snapshot(selectedProjectIDs: [], selectedAdditionIDs: [], sections: [.settings],
                                destination: base.appendingPathComponent("settings-only"), nativeRoots: noNativeRoots)
expect(empty.isEmpty)
// Real sparse files exercise production bounds without enormous fixture writes.
let bigRoots = try Native.trustedRoots(applicationSupport: folder("oversize/support"), documents: folder("oversize/docs"))
let bigProjects = (0..<5).map { project(UUID(), "Large " + String($0)) }
try encode(bigProjects, bigRoots[.lists]!.appendingPathComponent("library.json"))
for item in bigProjects {
    let file = bigRoots[.lists]!.appendingPathComponent(item.filename)
    fm.createFile(atPath: file.path, contents: nil)
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: UInt64(110 * 1024 * 1024)); try handle.close()
}
let byteDestination = base.appendingPathComponent("over-total-bytes")
rejects {
    _ = try Native.snapshot(selectedProjectIDs: Set(bigProjects.map(\.id)), selectedAdditionIDs: [],
                            sections: [.lists,.workspaces], destination: byteDestination, nativeRoots: bigRoots)
}
try expect(fm.contentsOfDirectory(atPath: byteDestination.path).isEmpty)
// The failed copy must free its partial bounded snapshot, not retain 440 MiB.
let oversizedIPA = bigRoots[.lists]!.appendingPathComponent(bigProjects[0].filename)
let largeHandle = try FileHandle(forWritingTo: oversizedIPA)
try largeHandle.truncate(atOffset: UInt64(Core.maxFile) + 1); try largeHandle.close()
let fileDestination = base.appendingPathComponent("over-file-bytes")
rejects {
    _ = try Native.snapshot(selectedProjectIDs: [bigProjects[0].id], selectedAdditionIDs: [],
                            sections: [.lists,.workspaces], destination: fileDestination, nativeRoots: bigRoots)
}
try expect(fm.contentsOfDirectory(atPath: fileDestination.path).isEmpty)
// index.json also consumes one slot, so 10,000 inert payload files exceed
// the exact core container file bound before the last output can be written.
let manyID = UUID()
let manyItem = IPATweak(id: manyID, name: "Many resources", roots: ["Many.framework"], addedAt: Date(), packageOnlyCode: false)
try encode([manyItem], bigRoots[.staged]!.appendingPathComponent("index.json"))
let manyDirectory = bigRoots[.staged]!.appendingPathComponent(manyID.uuidString + "/Many.framework")
try fm.createDirectory(at: manyDirectory, withIntermediateDirectories: true)
for index in 0..<Core.maxEntries {
    let file = manyDirectory.appendingPathComponent("resource-" + String(index) + ".bin")
    guard fm.createFile(atPath: file.path, contents: Data()) else { fatalError("fixture file") }
}
let countDestination = base.appendingPathComponent("over-file-count")
rejects {
    _ = try Native.snapshot(selectedProjectIDs: [], selectedAdditionIDs: [manyID],
                            sections: [.staged], destination: countDestination, nativeRoots: bigRoots)
}
try expect(fm.contentsOfDirectory(atPath: countDestination.path).isEmpty)
print("PASS \(checks) native schema adapter checks, actual native Codable types + real production transaction restore")
'''
with tempfile.TemporaryDirectory(prefix="native43-swift-") as directory:
    d = pathlib.Path(directory)
    (d / "main.swift").write_text(source + "\n" + test)
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), str(d / "main.swift"), "-o", str(d / "tests")], check=True)
    subprocess.run([str(d / "tests")], check=True)
