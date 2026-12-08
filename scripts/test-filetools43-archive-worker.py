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
        print("PASS actual overlay/tools actor isolation, optional/password routing (ZIP doubles), orphan cleanup and cancellation")
    }
}
'''
with tempfile.TemporaryDirectory(prefix="filetools43-worker-") as d:
    tmp = Path(d)
    (tmp / "Doubles.swift").write_text(STUBS)
    (tmp / "Check.swift").write_text(MAIN)
    names = ["BundleFileModel", "BundlePathGuard", "BundlePlistDocument", "BundleFileManager", "BundleFileTools", "FileTools43Safety"]
    sources = [ROOT / "ios-app/Apps" / (n + ".swift") for n in names]
    # The unrelated plist editor uses Darwin Foundation bridging. Only adapt that
    # dependency on Linux; manager/tools and actor sources are compiled unmodified.
    if sys.platform == "linux":
        plist = tmp / "BundlePlistDocument.swift"
        text = sources[2].read_text().replace("import Foundation", "import Foundation\nimport FoundationXML", 1)
        plist.write_text(text.replace("CFNumberIsFloatType(n)", "CFNumberIsFloatType(unsafeBitCast(n, to: CFNumber.self))"))
        sources[2] = plist
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5", "-warn-concurrency",
                    *map(str, sources),
                    str(tmp / "Doubles.swift"), str(tmp / "Check.swift"), "-o", str(tmp / "check")], check=True)
    subprocess.run([str(tmp / "check")], check=True)
