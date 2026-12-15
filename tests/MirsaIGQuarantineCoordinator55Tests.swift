import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Host-anchor ABI fixture, not a replacement for production traversal.
private var fixtureHost55: UnsafeMutablePointer<CChar>?
@_cdecl("MirsaHostHomePath")
func testHost55Path() -> UnsafePointer<CChar>? { fixtureHost55.map { UnsafePointer($0) } }
@_cdecl("MirsaHostHomeDupFD")
func testHost55FD() -> Int32 {
    guard let fixtureHost55 else { return -1 }
    return open(fixtureHost55, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
}

@main struct Coordinator55Tests {
    static var assertions = 0
    static func check(_ condition: @autoclosure () -> Bool) {
        precondition(condition()); assertions += 1
    }
    static func rejects(_ body: () throws -> Void) {
        do { try body(); preconditionFailure("accepted invalid input") }
        catch { assertions += 1 }
    }
    @MainActor static func main() throws {
        var busy: UUID?
        var released: [UUID] = []
        let gate = MirsaIGQuarantineCoordinator55(begin: {
            guard busy == nil else { return nil }
            let token = UUID(); busy = token; return token
        }, end: { token in
            released.append(token)
            if busy == token { busy = nil }
        })
        check(busy == nil && !gate.working) // default no mutation/reservation
        check(!gate.start(guestID: "com.atebits.Tweetie2", isContainer: true))
        check(!gate.start(guestID: "com.burbn.instagram", isContainer: false))
        check(gate.start(guestID: "com.burbn.instagram", isContainer: true))
        let first = busy
        check(!gate.start(guestID: "com.burbn.instagram", isContainer: true)) // double tap
        gate.cancelPreview()
        check(busy == first) // never release active worker
        gate.finish(retainForConfirmation: true)
        check(busy == first && !gate.working) // confirmation retains reservation
        check(gate.start(guestID: "com.burbn.instagram", isContainer: true))
        check(busy == first)
        gate.finish(retainForConfirmation: false)
        check(busy == nil && released.count == 1)
        busy = UUID()
        check(!gate.start(guestID: "com.burbn.instagram", isContainer: true))
        gate.close()
        check(busy != nil && released.count == 1) // close can't clear another owner
        check(!gate.start(guestID: "com.burbn.instagram", isContainer: true))
        busy = nil
        let second = MirsaIGQuarantineCoordinator55(begin: { let t = UUID(); busy = t; return t },
                                                  end: { if busy == $0 { busy = nil }; released.append($0) })
        check(second.start(guestID: "com.burbn.instagram", isContainer: true))
        second.close()
        check(busy != nil) // suspended task owns lease until it finishes
        second.finish(retainForConfirmation: true)
        check(busy == nil)
        second.finish(retainForConfirmation: false)
        check(released.count == 2) // no double release

        let fm = FileManager.default
        let host = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path + "/igq-ui55-" + UUID().uuidString
        fixtureHost55 = strdup(host)
        defer { free(fixtureHost55); fixtureHost55 = nil; try? fm.removeItem(atPath: host) }
        let guest = host + "/Library/Application Support/AirCardApps/Container/Data/com.burbn.instagram"
        let relative = "Library/Application Support/123/Notes"
        let notes = guest + "/" + relative
        try fm.createDirectory(atPath: notes, withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: URL(fileURLWithPath: notes + "/record"))
        rejects { _ = try MirsaIGQuarantineInput55.preview(reportName: nil) }
        check(fm.fileExists(atPath: notes))
        try fm.createDirectory(atPath: host + "/Documents/Diagnostics", withIntermediateDirectories: true)
        let name = "notes-probe-" + UUID().uuidString + ".txt"
        var info = stat(); check(lstat(guest, &info) == 0)
        let header = "notes_probe_version=1 mode=discovery_only\nexpected_data=<GUEST_DATA> exists=yes type=directory dev=\(info.st_dev) inode=\(info.st_ino) size=0 mtime=0\nactual_read_URL=UNAVAILABLE reason=no_verified_URL_bearing_boundary\nhooks_installed=0 instance_values_read=0\n"
        let report = host + "/Documents/Diagnostics/" + name
        try Data(header.utf8).write(to: URL(fileURLWithPath: report)); check(chmod(report, 0o600) == 0)
        rejects { _ = try MirsaIGQuarantineInput55.preview(reportName: name) } // incomplete
        try Data((header + "probe_complete=yes\n").utf8).write(to: URL(fileURLWithPath: report))
        check(chmod(report, 0o600) == 0)
        let (backend, preview) = try MirsaIGQuarantineInput55.preview(reportName: name)
        check(preview.selections.map { $0.relativePath } == [relative])
        check(preview.selections[0].bytes == 5 && !preview.blockedReasons.isEmpty)
        check(!fm.fileExists(atPath: host + "/.mirsa-ig-quarantine"))
        // Actual backend revalidation rejects a preview changed after UI confirmation.
        try Data("changed".utf8).write(to: URL(fileURLWithPath: notes + "/record"))
        rejects { _ = try backend.perform(preview) }
        let (current, fresh) = try MirsaIGQuarantineInput55.preview(reportName: name)
        let moved = try current.perform(fresh)
        check(moved.failures.isEmpty && !fm.fileExists(atPath: notes))
        // New helper, no probe needed for restore listing.
        try fm.removeItem(atPath: report)
        let (recovery, listing) = try MirsaIGQuarantineInput55.recovery()
        check(listing.tickets.count == 1 && listing.rejected.isEmpty)
        try fm.createDirectory(atPath: notes, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: URL(fileURLWithPath: notes + "/new"))
        let conflicts = try recovery.restore(listing.tickets[0])
        check(!conflicts.isEmpty && fm.fileExists(atPath: notes + "/new"))
        print("PASS coordinator and production input assertions \(assertions)")
        print("LIMIT Linux test commitment only, native lease implementation, SwiftUI typecheck and device verification require native CI")
    }
}
