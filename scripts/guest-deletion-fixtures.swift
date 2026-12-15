let fm = FileManager.default
let ig = "com.burbn.instagram", x = "com.atebits.Tweetie2"
var checks = 0
func check(_ condition: Bool, _ label: String) {
    precondition(condition, label); checks += 1; print("PASS " + label)
}
func rejects(_ label: String, _ operation: () throws -> Void) {
    do { try operation(); fatalError("Expected rejection: " + label) }
    catch { check(true, label) }
}
struct Fixture {
    let base: URL
    var parent: URL { base.appendingPathComponent("Library/Application Support") }
    var root: URL { parent.appendingPathComponent("AirCardApps") }
    init() throws {
        base = fm.temporaryDirectory.appendingPathComponent("guest-delete-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        for id in [ig, x] {
            for relative in ["Container/Applications/" + id + ".app", "Container/Data/" + id] {
                let folder = root.appendingPathComponent(relative)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data((id + relative).utf8).write(to: folder.appendingPathComponent("sentinel"))
            }
            for (folder, ext) in [("Originals", ".ipa"), ("Icons", ".png")] {
                let directory = root.appendingPathComponent(folder)
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(id.utf8).write(to: directory.appendingPathComponent(id + ext))
            }
        }
    }
    func plan(_ id: String, ids: [String] = [ig, x]) throws -> GuestDeletionSafety.Plan {
        try GuestDeletionSafety.plan(root: root, trustedParent: parent, trustedSandboxRoot: base, ids: ids, target: id)
    }
    func fingerprints(_ id: String) throws -> [String] {
        let plan = try self.plan(id)
        return try plan.targets.map { url in
            let identity = try GuestDeletionSafety.identity(url)!
            let contents = url.pathExtension == "ipa" || url.pathExtension == "png" ? url : url.appendingPathComponent("sentinel")
            return "\(identity.device):\(identity.inode):" + (try Data(contentsOf: contents)).base64EncodedString()
        }
    }
    func clean() { try? fm.removeItem(at: base) }
}
for order in [[ig, x], [x, ig]] {
    let f = try Fixture(); defer { f.clean() }
    let other = order[1], before = try f.fingerprints(other)
    var index = [ig, x]
    try GuestDeletionSafety.removeAndCommit(f.plan(order[0])) { index.removeAll { $0 == order[0] } }
    check(try f.fingerprints(other) == before, "survivor bytes and inode preserved deleting " + order[0])
    check(index == [other], "index removes only requested identity")
    try GuestDeletionSafety.removeAndCommit(f.plan(other, ids: index)) { index = [] }
    check(index.isEmpty, "both deletion orders complete")
}
for id in ["../com.burbn.instagram", "a/b", "a..b", ".", "", "a.é", "/a.b"] {
    let f = try Fixture(); defer { f.clean() }
    rejects("malformed ID " + id) { _ = try f.plan(id, ids: [id, ig]) }
}
do {
    let f = try Fixture(); defer { f.clean() }
    rejects("duplicate DB identity") { _ = try f.plan(ig, ids: [ig, ig, x]) }
    let parent = f.root.appendingPathComponent("Container/Applications")
    let moved = f.root.appendingPathComponent("SavedApplications")
    try fm.moveItem(at: parent, to: moved)
    try fm.createSymbolicLink(at: parent, withDestinationURL: moved)
    rejects("ancestor symlink") { _ = try f.plan(x) }
}
do {
    let f = try Fixture(); defer { f.clean() }
    let data = f.root.appendingPathComponent("Container/Data/")
    try fm.removeItem(at: data.appendingPathComponent(x))
    try fm.createSymbolicLink(at: data.appendingPathComponent(x), withDestinationURL: data.appendingPathComponent(ig))
    rejects("leaf symlink alias to other guest") { _ = try f.plan(x) }
}
do {
    let f = try Fixture(); defer { f.clean() }
    let original = f.root.appendingPathComponent("Originals")
    try fm.removeItem(at: original.appendingPathComponent(x + ".ipa"))
    try fm.linkItem(at: original.appendingPathComponent(ig + ".ipa"), to: original.appendingPathComponent(x + ".ipa"))
    rejects("cross-guest hardlink alias") { _ = try f.plan(x) }
}
do {
    let f = try Fixture(); defer { f.clean() }
    let before = try f.fingerprints(ig), plan = try f.plan(x)
    let link = f.root.appendingPathComponent("Container/Data/" + x + "/other-guest")
    try fm.createSymbolicLink(at: link, withDestinationURL: f.root.appendingPathComponent("Container/Data/" + ig))
    try GuestDeletionSafety.remove(plan)
    check(try f.fingerprints(ig) == before, "nested symlink unlinked without following")
}
do {
    let f = try Fixture(); defer { f.clean() }
    let plan = try f.plan(x), before = try f.fingerprints(x)
    var index = [ig, x]
    do {
        try await GuestDeletionSafety.requireBackup(plan) { throw GuestDeletionSafety.Failure(message: "fixture backup failure") }
        try GuestDeletionSafety.removeAndCommit(plan) { index.removeAll { $0 == x } }
        fatalError("backup failure accepted")
    } catch { check(try index == [ig, x] && f.fingerprints(x) == before, "backup failure preserves files and index") }
    rejects("delete failure propagated") {
        try GuestDeletionSafety.removeAndCommit(plan, remover: { _ in throw GuestDeletionSafety.Failure(message: "fixture removal failure") }) {
            index.removeAll { $0 == x }
        }
    }
    check(try index == [ig, x] && f.fingerprints(x) == before, "delete failure preserves index and files")
    rejects("DB write failure propagated") {
        try GuestDeletionSafety.removeAndCommit(plan) { throw GuestDeletionSafety.Failure(message: "fixture DB write failure") }
    }
    check(index == [ig, x], "DB failure does not drop in-memory index")
}
do {
    let f = try Fixture(); defer { f.clean() }
    let plan = try f.plan(x), target = f.root.appendingPathComponent("Container/Data/" + x)
    try fm.moveItem(at: target, to: target.appendingPathExtension("old"))
    try fm.createDirectory(at: target, withIntermediateDirectories: false)
    rejects("post-backup inode replacement") { try GuestDeletionSafety.remove(plan) }
}
for component in ["Library", "Library/Application Support"] {
    let f = try Fixture(); defer { f.clean() }
    let target = f.base.appendingPathComponent(component)
    let moved = f.base.appendingPathComponent("moved-" + UUID().uuidString)
    try fm.moveItem(at: target, to: moved)
    try fm.createSymbolicLink(at: target, withDestinationURL: moved)
    rejects("reject symlink below sandbox at " + component) { _ = try f.plan(x) }
}
for component in ["Documents", "Documents/Backups", "Documents/Backups/" + x] {
    let f = try Fixture(); defer { f.clean() }
    let target = f.base.appendingPathComponent(component)
    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    let other = f.base.appendingPathComponent("elsewhere-" + UUID().uuidString)
    try fm.createDirectory(at: other, withIntermediateDirectories: false)
    try fm.createSymbolicLink(at: target, withDestinationURL: other)
    rejects("reject aliased backup ancestry " + component) {
        _ = try GuestDeletionSafety.backupDirectory(sandbox: f.base, id: x)
    }
}
do {
    let f = try Fixture(); defer { f.clean() }
    try fm.createDirectory(at: f.base.appendingPathComponent("Documents"), withIntermediateDirectories: false)
    let backup = try GuestDeletionSafety.backupDirectory(sandbox: f.base, id: x)
    check(backup.path.hasSuffix("Documents/Backups/" + x), "UUID backup directory is guest-scoped")
    let plan = try f.plan(x)
    var index = [ig, x]
    var count = 0
    rejects("partial checked deletion failure") {
        try GuestDeletionSafety.removeAndCommit(plan, remover: { path in
            count += 1
            if count == 2 { throw GuestDeletionSafety.Failure(message: "fixture second-path failure") }
            try fm.removeItem(at: path)
        }) { index.removeAll { $0 == x } }
    }
    check(index == [ig, x], "partial removal retains index")
    check(fm.fileExists(atPath: f.root.appendingPathComponent("Container/Data/" + x).path), "partial failure retains remaining data")
}
do {
    let f = try Fixture(); defer { f.clean() }
    let alias = f.base.deletingLastPathComponent().appendingPathComponent("sandbox-alias-" + UUID().uuidString)
    defer { try? fm.removeItem(at: alias) }
    try fm.createSymbolicLink(at: alias, withDestinationURL: f.base)
    let parent = alias.appendingPathComponent("Library/Application Support")
    let plan = try GuestDeletionSafety.plan(root: parent.appendingPathComponent("AirCardApps"),
        trustedParent: parent, trustedSandboxRoot: f.base, ids: [ig, x], target: x)
    try GuestDeletionSafety.revalidate(plan)
    check(true, "legitimate alias above trusted sandbox descendants accepted")
}
print("SUCCESS \(checks) executable production-helper fixture checks")
