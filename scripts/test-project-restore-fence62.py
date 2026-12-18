#!/usr/bin/env python3
"""Run actual native restore authorization with the real project fence offline."""
from pathlib import Path
import os
import shlex
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
host = (root / "ios-app/Apps/PortableBackup43NativeHost.swift").read_text()
actual = host[host.index("    private var restoreProjectLeases:"):host.index("    private var restoreProjects =")]
harness = r"""
import Foundation
enum PortableBackup43 {
    enum Section: Hashable { case lists, workspaces, staged, settings, files }
    enum Failure: Error { case invalid }
}
@MainActor final class PersonalAppsLibrary {
    struct Record { let id: UUID }
    static let shared = PersonalAppsLibrary()
    var apps: [Record] = []
    var loadError: String?
    func beginMutation(for id: UUID, exclusive: Bool) throws -> PersonalProjectMutationFence.Lease {
        try PersonalProjectMutationFence.shared.begin(PersonalProjectMutationFence.shared.ticket(for: id), exclusive: exclusive)
    }
}
@MainActor final class Host {
    private var restoreProjects = Set<UUID>()
""" + actual + r"""
    func begin(_ ids: Set<UUID>, sections: Set<PortableBackup43.Section> = [.lists, .workspaces]) throws {
        restoreProjects = ids
        try beginProjectRestore(sections)
    }
    func end() { endProjectRestore() }
}
@main struct Check {
    @MainActor static func rejects(_ expected: PersonalProjectMutationFence.AccessError, _ work: () throws -> Void) {
        do { try work(); preconditionFailure("must reject") }
        catch let error as PersonalProjectMutationFence.AccessError { precondition(error == expected) }
        catch { preconditionFailure("unexpected error") }
    }
    @MainActor static func main() throws {
        let fence = PersonalProjectMutationFence.shared
        let one = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let two = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let new = UUID()
        let library = PersonalAppsLibrary.shared
        library.apps = [.init(id: one), .init(id: two)]
        try fence.replaceSnapshot([one: .init(), two: .init(isLocked: true)])
        let host = Host(), ticket = try fence.ticket(for: one)
        // Partial acquisition rolls back even if an earlier sorted project was open.
        rejects(.locked) { try host.begin([one, two]) }
        let afterRollback = try fence.begin(ticket, exclusive: true); fence.end(afterRollback)
        // New IDs and unselected protected projects are not modified by schema merge.
        try host.begin([one, new])
        rejects(.busy) { _ = try fence.begin(ticket) }
        rejects(.busy) { try fence.setPolicy(.init(isLocked: true), for: one) { _ in } }
        rejects(.busy) { try fence.replaceSnapshot([:]) }
        host.end(); host.end()
        let worker = try fence.begin(ticket)
        rejects(.busy) { try host.begin([one]) }
        fence.end(worker)
        try fence.setPolicy(.init(isArchived: true), for: two) { _ in }
        rejects(.archived) { try host.begin([two]) }
        library.loadError = "invalid index"
        rejects(.unavailable) { try host.begin([new]) }
        // Nonproject restoration does not need or alter project access.
        try host.begin([two], sections: [.settings])
        host.end()
        library.loadError = nil
        try host.begin([one])
        host.end()
        try fence.replaceSnapshot([one: .init(), two: .init(isArchived: true), new: .init(isLocked: true)])
        rejects(.stale) { _ = try fence.begin(ticket) }
        precondition(try fence.policy(for: new).isLocked)
        print("PASS actual restore authorization: lock/archive denial, multiowner rollback, active-worker exclusion, untouched protected projects, new imports, corrupt index, settings separation, lease release and snapshot generation")
    }
}
"""
# Avoid a throwing expression in precondition's nonthrowing autoclosure.
harness = harness.replace("precondition(try fence.policy(for: new).isLocked)",
                          "let restored = try fence.policy(for: new); precondition(restored.isLocked)")
runner = shlex.split(os.environ.get("SWIFT_RUNNER", ""))
with tempfile.TemporaryDirectory(prefix="mirsa62-restore-fence-") as temp:
    main, binary = Path(temp) / "check.swift", Path(temp) / "check"
    main.write_text(harness)
    production = [root / "ios-app/Apps" / name for name in
                  ["PersonalLibraryApp.swift", "PersonalProjectMutationFence.swift"]]
    subprocess.run(runner + ["swiftc", "-parse-as-library", "-swift-version", "5"] +
                   list(map(str, production)) + [str(main), "-o", str(binary)], check=True, timeout=90)
    subprocess.run(runner + [str(binary)], check=True, timeout=30)
restore = host[host.index("restoreRoots: {"):host.index("makeValidator:")]
assert restore.index("requireExclusiveAccess()") < restore.index("beginProjectRestore(sections)") < restore.index("trustedRoots()")
commit = host[host.index("private func didRestore()"):host.index("func selectFiles(")]
assert commit.index("endProjectRestore()") < commit.index("PersonalAppsLibrary.shared.reloadFromDisk()")
cleanup = host[host.index("endExclusiveAccess: {"):host.index("exportRoots: {")]
assert cleanup.index("endProjectRestore()") < cleanup.index("endExclusiveAccess()")
print("PASS native restore lifetime wiring (not Apple transaction or device evidence)")
