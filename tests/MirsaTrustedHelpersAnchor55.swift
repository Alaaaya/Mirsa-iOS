import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import ZIPFoundation
@_silgen_name("FixtureCapture") private func capture(_ path: UnsafePointer<CChar>, _ invalid: Int32)
@_silgen_name("FixtureAncestorAttempts") private func attempts() -> Int32

@main struct TrustedHelpersAnchor55 {
    static func check(_ condition: Bool) { precondition(condition) }
    static func rejects(_ body: () throws -> Void) {
        do { try body(); fatalError("unexpected acceptance") } catch {}
    }
    static func main() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("trusted55-" + UUID().uuidString)
        defer { try? fm.removeItem(at: home); try? fm.removeItem(atPath: home.path + "-replaced") }
        let guest = home.appendingPathComponent("Library/Application Support/AirCardApps/Container/Data/com.instagram")
        let destination = home.appendingPathComponent("Documents/private/backup.zip")
        try fm.createDirectory(at: guest.appendingPathComponent("Library/Caches/123/Notes"), withIntermediateDirectories: true)
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data("fixture data".utf8).write(to: guest.appendingPathComponent("file"))
        let invalid = CommandLine.arguments.contains("invalid")
        home.path.withCString { capture($0, invalid ? 1 : 0) }
        // Guest-controlled process globals must never become default trusted home.
        setenv("HOME", guest.path, 1); setenv("CFFIXED_USER_HOME", guest.path, 1)
        if invalid {
            rejects { _ = try MirsaGuestFileInventory55.export(bundleID: "com.instagram", guestRoot: guest) }
            rejects { _ = try GuestBackup55.create(root: guest, destination: destination) }
            rejects { _ = try MirsaIGQuarantine(canonicalHostHome: home.path, actualInstagramData: guest.path,
                completedDiagnosticFD: -1, trustedHostReportName: "notes-probe-" + UUID().uuidString + ".txt") }
            check(attempts() == 0)
            print("PASS invalid capture fails closed in all three helpers, no ancestor fallback")
            return
        }
        let inventory = try MirsaGuestFileInventory55.export(bundleID: "com.instagram", guestRoot: guest)
        check(inventory.path.hasPrefix(home.path + "/Documents/Diagnostics/"))
        rejects { _ = try MirsaGuestFileInventory55.export(bundleID: "com.instagram", guestRoot: guest, trustedHome: guest) }
        let backup = try GuestBackup55.create(root: guest, destination: destination)
        check(backup.isComplete)
        let zip = try Archive(url: destination, accessMode: .read)
        check(zip["data/file"] != nil)
        rejects { _ = try GuestBackup55.create(root: URL(fileURLWithPath: "/tmp"), destination: home.appendingPathComponent("escape.zip")) }
        let linked = home.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: linked, withDestinationURL: destination.deletingLastPathComponent())
        rejects { _ = try GuestBackup55.create(root: guest, destination: linked.appendingPathComponent("escape.zip")) }
        let unsafe = home.appendingPathComponent("unsafe")
        try fm.createDirectory(at: unsafe, withIntermediateDirectories: false)
        check(chmod(unsafe.path, 0o777) == 0)
        rejects { _ = try GuestBackup55.create(root: guest, destination: unsafe.appendingPathComponent("bad.zip")) }
        let raceOutput = destination.deletingLastPathComponent().appendingPathComponent("race.zip")
        let retained = destination.deletingLastPathComponent().appendingPathComponent("retained.zip")
        rejects {
            _ = try GuestBackup55.create(root: guest, destination: raceOutput, hooks: .init(beforeRead: { _, _ in
                try fm.moveItem(at: raceOutput, to: retained)
                try Data("replacement-preserved".utf8).write(to: raceOutput)
            }))
        }
        let replacement = try String(contentsOf: raceOutput, encoding: .utf8)
        check(replacement == "replacement-preserved")
        check(fm.fileExists(atPath: retained.path))
        var st = stat(); check(lstat(guest.path, &st) == 0)
        let name = "notes-probe-" + UUID().uuidString + ".txt"
        let report = home.appendingPathComponent("Documents/Diagnostics/" + name)
        let text = "notes_probe_version=1 mode=discovery_only\nexpected_data=<GUEST_DATA> exists=yes type=directory dev=\(st.st_dev) inode=\(st.st_ino) size=\(st.st_size) mtime=0\nactual_read_URL=UNAVAILABLE reason=no_verified_URL_bearing_boundary\nhooks_installed=0 instance_values_read=0\nprobe_complete=yes\n"
        let fd = open(report.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        check(fd >= 0); defer { close(fd) }
        check(text.withCString { write(fd, $0, text.utf8.count) } == text.utf8.count)
        let proof = try MirsaIGQuarantine.completedDiagnostic(canonicalHostHome: home.path, actualInstagramData: guest.path,
            completedDiagnosticFD: fd, trustedHostReportName: name)
        let backend = try MirsaIGQuarantine(canonicalHostHome: home.path, actualInstagramData: guest.path, proof: proof)
        _ = try backend.preview(exactRelativePaths: ["Library/Caches/123/Notes"])
        rejects { _ = try MirsaIGQuarantine(canonicalHostHome: guest.path, actualInstagramData: guest.path + "/child", proof: proof) }
        try fm.moveItem(atPath: home.path, toPath: home.path + "-replaced")
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        rejects { _ = try MirsaGuestFileInventory55.export(bundleID: "com.instagram", guestRoot: guest) }
        rejects { _ = try GuestBackup55.create(root: guest, destination: destination) }
        rejects { _ = try MirsaIGQuarantine(canonicalHostHome: home.path, actualInstagramData: guest.path, proof: proof) }
        check(attempts() == 0)
        print("PASS C anchor bridge in all helpers, guest environment trap, exact host, ZIP FD output, symlink destination, replaced capture, no ancestor access")
    }
}
