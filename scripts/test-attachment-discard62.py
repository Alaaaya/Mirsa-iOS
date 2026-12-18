#!/usr/bin/env python3
"""Execute the production cancellation body against isolated real files.
This verifies import ownership, not native SwiftUI lifecycle delivery."""
from pathlib import Path
import os, shlex, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
source = (root / "ios-app/Apps/OpenInProjectAttachment.swift").read_text()
discard = source[source.index("    private func discardUnattached()"):source.index("    private func refresh()")]
fixture = r'''
import Foundation
struct IPATweak { let id: UUID }
final class Tweaks {
    let root: URL
    var deleted = [UUID]()
    init(_ root: URL) { self.root = root }
    func delete(_ item: IPATweak) throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent(item.id.uuidString))
        deleted.append(item.id)
    }
}
final class Sheet {
    let tweaks: Tweaks
    var handedOff = false
    var completed = Set<UUID>()
    var importedWasCreated = false
    var imported: IPATweak?
    init(_ tweaks: Tweaks) { self.tweaks = tweaks }
    func dismiss() { discardUnattached() }
''' + discard + r'''
}
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("attachment-discard62-" + UUID().uuidString)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }
let library = Tweaks(root)
let sheet = Sheet(library)
func item() throws -> IPATweak {
    let item = IPATweak(id: UUID())
    try Data("fixture".utf8).write(to: root.appendingPathComponent(item.id.uuidString))
    return item
}
let existing = try item()
sheet.imported = existing
sheet.importedWasCreated = false
sheet.dismiss()
precondition(library.deleted.isEmpty && fm.fileExists(atPath: root.appendingPathComponent(existing.id.uuidString).path))
let fresh = try item()
sheet.imported = fresh
sheet.importedWasCreated = true
sheet.handedOff = true
sheet.dismiss()
precondition(library.deleted.isEmpty)
sheet.handedOff = false
sheet.completed = [UUID()]
sheet.dismiss()
precondition(library.deleted.isEmpty)
sheet.completed = []
sheet.dismiss()
precondition(library.deleted == [fresh.id] && sheet.imported == nil && !sheet.importedWasCreated)
sheet.dismiss()
precondition(library.deleted == [fresh.id])
precondition(fm.fileExists(atPath: root.appendingPathComponent(existing.id.uuidString).path))
print("PASS actual cancellation body preserves existing/deduplicated or handed-off additions; discards only new unattached owned source once")
'''
with tempfile.TemporaryDirectory(prefix="discard62-") as tmp:
    path = Path(tmp)
    main, binary = path / "main.swift", path / "check"
    main.write_text(fixture)
    runner = shlex.split(os.environ.get("SWIFT_RUNNER", ""))
    subprocess.run(runner + ["swiftc", str(main), "-o", str(binary)], check=True, timeout=90)
    subprocess.run(runner + [str(binary)], check=True, timeout=30)
start = source[source.index("    private func start(automatic:"):]
assert start.index("let existingIDs = Set(tweaks.items.map") < start.index("try await tweaks.addFile")
assert "importedWasCreated = !existingIDs.contains(item.id)" in start
print("PASS native import ownership captured before await and linked to returned UUID, not inferred from filename/hash")
