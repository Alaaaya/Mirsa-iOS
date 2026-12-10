import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif
@main struct Tests {
    @MainActor static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("backup-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source"), dest = root.appendingPathComponent("destination")
        try fm.createDirectory(at: source.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dest.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try Data("new".utf8).write(to: source.appendingPathComponent("Documents/data"))
        try Data("old".utf8).write(to: dest.appendingPathComponent("Documents/data"))
        try Data("keep".utf8).write(to: dest.appendingPathComponent("Documents/extra"))
        try AppsStore.mergeLocalData(from: source, into: dest)
        let data = try String(contentsOf: dest.appendingPathComponent("Documents/data"), encoding: .utf8)
        let extra = try String(contentsOf: dest.appendingPathComponent("Documents/extra"), encoding: .utf8)
        assert(data == "new", "Restore did not replace matching file"); assert(extra == "keep", "Restore removed unrelated file")
        // Exercise a symlinked ancestor, as Darwin temporary paths alias /private/var.
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: root)
        try Data("aliased".utf8).write(to: source.appendingPathComponent("Documents/data"))
        try AppsStore.mergeLocalData(from: alias.appendingPathComponent("source"), into: dest)
        let aliased = try String(contentsOf: dest.appendingPathComponent("Documents/data"), encoding: .utf8)
        assert(aliased == "aliased", "Restore through aliased ancestor failed")
        try fm.createSymbolicLink(atPath: dest.appendingPathComponent("link").path, withDestinationPath: "/etc/passwd")
        do { try AppsStore.validateLocalTree(dest); fatalError("Accepted symlink") } catch {}
        try fm.removeItem(at: dest.appendingPathComponent("link"))
        try fm.linkItem(at: dest.appendingPathComponent("Documents/data"), to: dest.appendingPathComponent("hardlink"))
        do { try AppsStore.validateLocalTree(dest); fatalError("Accepted hardlink") } catch {}
        try fm.removeItem(at: dest.appendingPathComponent("hardlink"))
        try fm.createDirectory(at: source.appendingPathComponent("Documents/extra"), withIntermediateDirectories: true)
        do { try AppsStore.mergeLocalData(from: source, into: dest); fatalError("Accepted type conflict") } catch {}
        print("PASS local merge preserves extras, replaces matching files, rejects symlinks/hardlinks/type conflicts")
    }
}
