import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main struct QuarantineTests {
    static var passed = 0
    static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw MirsaIGQuarantine.Failure("TEST FAILED \(message)") }
        passed += 1
    }
    static func rejects(_ message: String, _ body: () throws -> Void) throws {
        do { try body() } catch { passed += 1; return }
        throw MirsaIGQuarantine.Failure("TEST FAILED accepted \(message)")
    }
    final class Fixture {
        let home: String
        let guest: String
        let first = "Library/Caches/123/Notes"
        let second = "Library/Application Support/456/Notes"
        let fm = FileManager.default
        var reportName = ""
        init() throws {
            // /tmp on Darwin can be symlinked. Resolve only the fixture parent;
            // production deliberately rejects any unresolved ancestor symlink.
            let parent = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
            home = parent + "/igq-" + UUID().uuidString
            guest = home + "/data/instagram"
            try fm.createDirectory(atPath: guest + "/" + first, withIntermediateDirectories: true)
            try Data("notes-data".utf8).write(to: URL(fileURLWithPath: guest + "/" + first + "/record.bin"))
        }
        deinit { try? fm.removeItem(atPath: home) } // ONLY disposable test fixtures.
        func addSecond() throws {
            try fm.createDirectory(atPath: guest + "/" + second, withIntermediateDirectories: true)
            try Data("second".utf8).write(to: URL(fileURLWithPath: guest + "/" + second + "/record.bin"))
        }
        func diagnostic(complete: Bool = true, mismatch: Bool = false) throws -> Int32 {
            var s = stat(); _ = lstat(guest, &s)
            let r = "notes_probe_version=1 mode=discovery_only\nexpected_data=<GUEST_DATA> exists=yes type=directory dev=\(s.st_dev) inode=\(mismatch ? 0 : s.st_ino) size=\(s.st_size) mtime=0\nactual_read_URL=UNAVAILABLE reason=no_verified_URL_bearing_boundary\nhooks_installed=0 instance_values_read=0\n" + (complete ? "probe_complete=yes\n" : "")
            try fm.createDirectory(atPath: home + "/Documents/Diagnostics", withIntermediateDirectories: true)
            reportName = "notes-probe-" + UUID().uuidString + ".txt"
            let path = home + "/Documents/Diagnostics/" + reportName
            let fd = open(path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw MirsaIGQuarantine.Failure("fixture report create") }
            _ = r.withCString { write(fd, $0, r.utf8.count) }; return fd
        }
        func backend() throws -> MirsaIGQuarantine {
            let fd = try diagnostic(); defer { close(fd) }
            let proof = try MirsaIGQuarantine.completedDiagnostic(canonicalHostHome: home, actualInstagramData: guest, completedDiagnosticFD: fd, trustedHostReportName: reportName)
            return try MirsaIGQuarantine(canonicalHostHome: home, actualInstagramData: guest, proof: proof)
        }
        func exists(_ relative: String) -> Bool { fm.fileExists(atPath: guest + "/" + relative) }
        func contents(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }
        func inode(_ path: String) -> UInt64 { var s = stat(); _ = lstat(path, &s); return UInt64(s.st_ino) }
    }
    static func main() throws {
        do {
            let f = try Fixture(); let b = try f.backend()
            let before = try f.contents(f.guest + "/" + f.first + "/record.bin")
            let ino = f.inode(f.guest + "/" + f.first)
            let p = try b.preview(exactRelativePaths: [f.first], includeWholeCaches: true)
            try expect(p.blockedReasons.count == 1 && p.selections.count == 1, "whole caches blocked but Notes selectable")
            try expect(f.exists(f.first) && !f.fm.fileExists(atPath: f.home + "/.mirsa-ig-quarantine"), "preview never mutates")
            try expect(p.selections[0].entries.count == 2 && p.selections[0].bytes == 10, "exact counts and bytes")
            try expect(p.warning.contains("unavailable"), "mapping warning")
            let r = try b.confirm(p)
            try expect(r.failures.isEmpty && r.moved == [f.first] && !f.exists(f.first), "atomic move")
            let stored = f.home + "/.mirsa-ig-quarantine/" + r.ticket.quarantineName + "/item-0"
            try expect(f.inode(stored) == ino && f.contents(stored + "/record.bin") == before, "same inode and bytes in quarantine")
            try rejects("double confirmation") { _ = try b.confirm(p) }
            try expect(b.restore(r.ticket).isEmpty, "restore clean")
            try expect(f.inode(f.guest + "/" + f.first) == ino && f.contents(f.guest + "/" + f.first + "/record.bin") == before, "restore exact inode and bytes")
            try expect(f.fm.fileExists(atPath: stored.replacingOccurrences(of: "/item-0", with: "/receipt.json")), "receipt retained")
            let r2 = try b.confirm(b.preview(exactRelativePaths: [f.first]))
            try expect(r.ticket.quarantineName != r2.ticket.quarantineName, "unique quarantine retains earlier")
        }
        do {
            let f = try Fixture(); let b = try f.backend()
            for path in ["../Notes", "/Library/Caches/123/Notes", "Library/Caches/abc/Notes", "Library/Caches/123/Notes/../Notes", "Documents", "Library/Preferences", "Library/Caches/123/Notes/", "Library/Caches/123/Notes\0"] {
                try rejects("path \(path)") { _ = try b.preview(exactRelativePaths: [path]) }
            }
            try rejects("duplicate") { _ = try b.preview(exactRelativePaths: [f.first, f.first]) }
            let p = try b.preview(exactRelativePaths: [], includeWholeCaches: true)
            try rejects("blocked-only confirmation") { _ = try b.confirm(p) }
            try rejects("missing exact numeric root") { _ = try b.preview(exactRelativePaths: ["Library/Caches/987/Notes"]) }
        }
        for kind in ["symlink-leaf", "symlink-file", "hardlink", "auth", "fifo", "ancestor"] {
            let f = try Fixture(); let b = try f.backend()
            let leaf = f.guest + "/" + f.first
            switch kind {
            case "symlink-leaf": try f.fm.removeItem(atPath: leaf); _ = symlink("/tmp", leaf)
            case "symlink-file": _ = symlink("/etc/passwd", leaf + "/outside")
            case "hardlink": _ = link(leaf + "/record.bin", leaf + "/linked")
            case "auth": try Data().write(to: URL(fileURLWithPath: leaf + "/session.db"))
            case "fifo": _ = mkfifo(leaf + "/pipe", 0o600)
            default:
                try f.fm.moveItem(atPath: f.guest + "/Library/Caches", toPath: f.home + "/external")
                _ = symlink(f.home + "/external", f.guest + "/Library/Caches")
            }
            try rejects(kind) { _ = try b.preview(exactRelativePaths: [f.first]) }
        }
        do {
            let f = try Fixture()
            for mode in 0...1 {
                let fd = try f.diagnostic(complete: mode != 0, mismatch: mode == 1); defer { close(fd) }
                try rejects("incomplete or mismatched completion") { _ = try MirsaIGQuarantine(canonicalHostHome: f.home, actualInstagramData: f.guest, completedDiagnosticFD: fd, trustedHostReportName: f.reportName) }
            }
            let fd = try f.diagnostic(); defer { close(fd) }
            try rejects("external root") { _ = try MirsaIGQuarantine(canonicalHostHome: f.home, actualInstagramData: "/tmp", completedDiagnosticFD: fd, trustedHostReportName: f.reportName) }
            let proof = try MirsaIGQuarantine.completedDiagnostic(canonicalHostHome: f.home, actualInstagramData: f.guest, completedDiagnosticFD: fd, trustedHostReportName: f.reportName)
            try f.fm.moveItem(atPath: f.guest, toPath: f.home + "/old")
            try f.fm.createDirectory(atPath: f.guest, withIntermediateDirectories: true)
            try rejects("stale diagnostic inode") { _ = try MirsaIGQuarantine(canonicalHostHome: f.home, actualInstagramData: f.guest, proof: proof) }
        }
        do {
            let f = try Fixture(); let b = try f.backend()
            let p = try b.preview(exactRelativePaths: [f.first])
            try Data("changed".utf8).write(to: URL(fileURLWithPath: f.guest + "/" + f.first + "/record.bin"))
            try rejects("changed preview") { _ = try b.confirm(p) }
            try expect(f.exists(f.first) && !f.fm.fileExists(atPath: f.home + "/.mirsa-ig-quarantine"), "changed preview no move")
        }
        do {
            let f = try Fixture(); let b = try f.backend()
            let result = try b.confirm(b.preview(exactRelativePaths: [f.first]))
            try f.fm.createDirectory(atPath: f.guest + "/" + f.first, withIntermediateDirectories: true)
            try Data("new-notes".utf8).write(to: URL(fileURLWithPath: f.guest + "/" + f.first + "/new.bin"))
            let stored = f.home + "/.mirsa-ig-quarantine/" + result.ticket.quarantineName + "/item-0"
            try expect(b.restore(result.ticket).count == 1, "destination conflict")
            try expect(f.exists(f.first + "/new.bin") && f.fm.fileExists(atPath: stored + "/record.bin"), "preserve both")
        }
        do {
            let f = try Fixture(); let b = try f.backend()
            let result = try b.confirm(b.preview(exactRelativePaths: [f.first]))
            let receipt = f.home + "/.mirsa-ig-quarantine/" + result.ticket.quarantineName + "/receipt.json"
            try Data("{tampered}".utf8).write(to: URL(fileURLWithPath: receipt))
            try rejects("tampered receipt") { _ = try b.restore(result.ticket) }
            try expect(!f.exists(f.first), "tamper no restoration")
        }
        do {
            let f = try Fixture(); try f.addSecond(); let b = try f.backend()
            let p = try b.preview(exactRelativePaths: [f.first, f.second])
            b.beforeMove = { i in if i == 1 { try! f.fm.removeItem(atPath: f.guest + "/" + p.selections[1].relativePath) } }
            let result = try b.confirm(p)
            try expect(!result.failures.isEmpty && result.moved.isEmpty, "partial failure safe rollback")
            try expect(f.exists(p.selections[0].relativePath), "rolled back first original")
        }
        do {
            let f = try Fixture(); try f.addSecond(); let b = try f.backend()
            let p = try b.preview(exactRelativePaths: [f.first, f.second])
            b.beforeMove = { i in if i == 1 {
                try! f.fm.createDirectory(atPath: f.guest + "/" + p.selections[0].relativePath, withIntermediateDirectories: true)
                try! f.fm.removeItem(atPath: f.guest + "/" + p.selections[1].relativePath)
            } }
            let result = try b.confirm(p)
            try expect(result.failures.count == 2 && result.moved.count == 1, "rollback conflict exact error")
            try expect(f.exists(p.selections[0].relativePath) && f.fm.fileExists(atPath: f.home + "/.mirsa-ig-quarantine/" + result.ticket.quarantineName + "/item-0/record.bin"), "rollback preserves both")
        }
        do {
            let f = try Fixture(); let b = try f.backend()
            let p = try b.preview(exactRelativePaths: [f.first])
            b.beforeMove = { _ in
                let q = f.home + "/.mirsa-ig-quarantine"
                let name = try! f.fm.contentsOfDirectory(atPath: q).first!
                try! f.fm.createDirectory(atPath: q + "/" + name + "/item-0", withIntermediateDirectories: false)
                try! Data("collision".utf8).write(to: URL(fileURLWithPath: q + "/" + name + "/item-0/sentinel"))
            }
            let r = try b.perform(p)
            try expect(r.moved.isEmpty && r.failures.count == 1 && f.exists(f.first), "move collision no source mutation")
            try expect(f.fm.fileExists(atPath: f.home + "/.mirsa-ig-quarantine/" + r.ticket.quarantineName + "/item-0/sentinel"), "exclusive rename preserves existing destination")
        }
        do {
            let f = try Fixture(); let fd = try f.diagnostic(); defer { close(fd) }
            let trusted = f.home + "/Documents/Diagnostics/" + f.reportName
            _ = link(trusted, f.home + "/report-hardlink")
            try rejects("hardlinked diagnostic") { _ = try MirsaIGQuarantine.completedDiagnostic(canonicalHostHome: f.home, actualInstagramData: f.guest, completedDiagnosticFD: fd, trustedHostReportName: f.reportName) }
        }
        do {
            let f = try Fixture(); let fd = try f.diagnostic(); defer { close(fd) }
            let name = f.reportName
            let path = f.home + "/Documents/Diagnostics/" + name
            try f.fm.moveItem(atPath: path, toPath: f.home + "/detached-report")
            _ = symlink(f.home + "/detached-report", path)
            try rejects("symlinked trusted diagnostic") { _ = try MirsaIGQuarantine.completedDiagnostic(canonicalHostHome: f.home, actualInstagramData: f.guest, completedDiagnosticFD: fd, trustedHostReportName: name) }
        }
        do {
            let f = try Fixture(); let b = try f.backend()
            let r = try b.perform(b.preview(exactRelativePaths: [f.first]))
            let q = f.home + "/.mirsa-ig-quarantine/" + r.ticket.quarantineName
            try f.fm.moveItem(atPath: q, toPath: f.home + "/detached-q")
            _ = symlink(f.home + "/detached-q", q)
            try rejects("quarantine symlink") { _ = try b.restore(r.ticket) }
            try expect(!f.exists(f.first), "unsafe restore no move")
        }
        do {
            let f = try Fixture(); let b = try f.backend()
            let p = try b.preview(exactRelativePaths: [f.first])
            try f.fm.moveItem(atPath: f.guest, toPath: f.home + "/old-guest")
            try f.fm.createDirectory(atPath: f.guest, withIntermediateDirectories: true)
            try rejects("guest replacement after preview") { _ = try b.perform(p) }
        }
        print("PASS \(passed) production-helper quarantine assertions")
    }
}
