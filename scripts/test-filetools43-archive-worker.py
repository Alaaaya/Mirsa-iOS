#!/usr/bin/env python3
"""Compile actual overlay manager/tools + actor; ZIP engines are explicit test doubles.
This tests isolation/publication/password routing, not native ZIP crypto or SwiftUI.
"""
import os
from pathlib import Path
import subprocess
import tempfile
import sys
ROOT = Path(__file__).resolve().parents[1]
STUBS = r'''
import Foundation
enum BundleZipWriter {
    static func write(tree: URL, rootName: String, to url: URL, password: String? = nil) throws {
        try Data((password ?? "clear").utf8).write(to: url)
        if password == "cancel-after-write" { withUnsafeCurrentTask { $0?.cancel() } }
    }
}
enum BundleZipExtractor {
    static func extract(archive: URL, to url: URL, password: String? = nil) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try Data((password ?? "clear").utf8).write(to: url.appendingPathComponent("result.txt"))
    }
}
'''
MAIN = r'''
import Foundation
@main struct Check {
    static func main() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent("App.app"), stage = tmp.appendingPathComponent("stage")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: root.appendingPathComponent("hello.zip"))
        let manager = try BundleFileManager(root: root, stagingDirectory: stage)
        let snapshot = try JSONEncoder().encode(manager.overlay)
        func request(_ extracting: Bool, _ password: String?) -> FileTools43ArchiveRequest {
            FileTools43ArchiveRequest(root: root, staging: stage, overlay: snapshot,
                path: "hello.zip", directory: "", extracting: extracting, password: password)
        }
        let worker = FileTools43ArchiveWorker()
        for extracting in [false, true] {
            for password: String? in [nil, "secret"] {
                let result = try await worker.run(request(extracting, password))
                precondition(manager.overlay.isEmpty, "live overlay must not mutate on worker")
                let updated = try JSONDecoder().decode(BundleOverlay.self, from: result.overlay)
                precondition(updated.ops.count == 1 && result.blobs.count == 1)
                let payload = extracting ? result.blobs[0].appendingPathComponent("result.txt") : result.blobs[0]
                let text = try String(contentsOf: payload, encoding: .utf8)
                precondition(text == (password ?? "clear"), "password routing")
                result.discard()
                precondition(!fm.fileExists(atPath: result.blobs[0].path), "discard orphan blobs")
            }
        }
        let afterWrite = Task { try await worker.run(request(false, "cancel-after-write")) }
        do { _ = try await afterWrite.value; fatalError("cancelled output accepted") }
        catch is CancellationError {}
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await worker.run(request(false, nil))
        }
        do { _ = try await cancelled.value; fatalError("cancelled operation accepted") }
        catch is CancellationError {}
        let remaining = try fm.contentsOfDirectory(atPath: stage.path)
        precondition(remaining.isEmpty)
        let fence = PersonalProjectMutationFence()
        let project = UUID()
        try fence.replaceSnapshot([project: PersonalProjectPolicy()])
        let ticket = try fence.ticket(for: project)
        let authorizer: BundleMutationGuard = {
            let lease = try fence.begin(ticket)
            return { fence.end(lease) }
        }
        let ownedStage = tmp.appendingPathComponent("owned-stage")
        let owned = try BundleFileManager(root: root, stagingDirectory: ownedStage, mutationGuard: authorizer)
        try owned.stageNewFile(in: "", name: "editable.txt", text: "before")
        let baseline = owned.overlay
        let filesBefore = try fm.contentsOfDirectory(atPath: ownedStage.path)
        let signed = tmp.appendingPathComponent("signed")
        try fence.setPolicy(PersonalProjectPolicy(isLocked: true), for: project) { _ in }
        let denied: [() throws -> Void] = [
            { try owned.stageRename("editable.txt", to: "renamed.txt") },
            { try owned.stageDelete("editable.txt") },
            { try owned.stageImport(from: root.appendingPathComponent("hello.zip"), intoDirectory: "") },
            { _ = try owned.stageWrite("editable.txt", text: "after") },
            { _ = try owned.stageWrite("editable.txt", data: Data("after".utf8)) },
            { try owned.unstage(at: 0) },
            { try owned.discardAll() },
            { _ = try owned.copyBlob(from: root.appendingPathComponent("hello.zip")) },
            { try owned.apply(to: signed) },
            { try owned.replaceOverlay(BundleOverlay()) },
            { try owned.stageMakeDirectory(in: "", name: "folder") },
            { try owned.stageNewFile(in: "", name: "new.txt") },
            { _ = try owned.stageCopy("editable.txt", toDirectory: "", name: "copy.txt") },
            { try owned.stageMove("editable.txt", toDirectory: "", name: "moved.txt") },
            { try owned.stageWriteRaw("editable.txt", data: Data("raw".utf8)) },
            { _ = try owned.stageZip("editable.txt", intoDirectory: "") },
            { _ = try owned.stageUnzip("hello.zip", intoDirectory: "") }
        ]
        for operation in denied {
            do { try operation(); fatalError("locked manager mutated") }
            catch is PersonalProjectMutationFence.AccessError {}
        }
        let uncreated = tmp.appendingPathComponent("must-not-create")
        do {
            _ = try BundleFileManager(root: root, stagingDirectory: uncreated, mutationGuard: authorizer)
            fatalError("locked constructor wrote staging")
        } catch is PersonalProjectMutationFence.AccessError {}
        precondition(!fm.fileExists(atPath: uncreated.path))
        precondition(owned.overlay == baseline)
        let filesAfter = try fm.contentsOfDirectory(atPath: ownedStage.path)
        precondition(filesAfter == filesBefore)
        let oldRequest = FileTools43ArchiveRequest(root: root, staging: ownedStage,
            overlay: try JSONEncoder().encode(baseline), path: "editable.txt",
            directory: "", extracting: false, password: nil, mutationGuard: authorizer)
        do { _ = try await worker.run(oldRequest); fatalError("locked worker mutated") }
        catch is PersonalProjectMutationFence.AccessError {}
        try fence.setPolicy(PersonalProjectPolicy(), for: project) { _ in }
        // Unlock never resurrects the old browser or its queued archive request.
        do { _ = try await worker.run(oldRequest); fatalError("stale worker revived") }
        catch is PersonalProjectMutationFence.AccessError {}
        precondition(owned.overlay == baseline)
        print("PASS actual overlay/tools actor isolation, optional/password routing (ZIP doubles), orphan cleanup and cancellation")
        print("PASS 17 actual manager mutation routes + constructor/worker fail closed and unlock cannot revive queued archive work")
    }
}
'''
with tempfile.TemporaryDirectory(prefix="filetools43-worker-") as d:
    tmp = Path(d)
    (tmp / "Doubles.swift").write_text(STUBS)
    (tmp / "Check.swift").write_text(MAIN)
    names = ["PersonalProjectMutationFence", "PersonalLibraryApp", "BundleFileModel", "BundlePathGuard", "BundlePlistDocument", "BundleFileManager", "BundleFileTools", "FileTools43Safety"]
    sources = [ROOT / "ios-app/Apps" / (n + ".swift") for n in names]
    # The unrelated plist editor uses Darwin Foundation bridging. Only adapt that
    # dependency on Linux; manager/tools and actor sources are compiled unmodified.
    if sys.platform == "linux":
        plist = tmp / "BundlePlistDocument.swift"
        plist_index = names.index("BundlePlistDocument")
        text = sources[plist_index].read_text().replace("import Foundation", "import Foundation\nimport FoundationXML", 1)
        plist.write_text(text.replace("CFNumberIsFloatType(n)", "CFNumberIsFloatType(unsafeBitCast(n, to: CFNumber.self))"))
        sources[plist_index] = plist
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5", "-warn-concurrency",
                    *map(str, sources),
                    str(tmp / "Doubles.swift"), str(tmp / "Check.swift"), "-o", str(tmp / "check")], check=True)
    subprocess.run([str(tmp / "check")], check=True)
