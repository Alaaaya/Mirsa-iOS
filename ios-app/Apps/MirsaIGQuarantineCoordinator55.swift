import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Main-actor confined; cancel never releases a different operation's reservation.
// The lease is retained while a preview awaits explicit user confirmation.
@MainActor
final class MirsaIGQuarantineCoordinator55 {
    private(set) var lease: UUID?
    private(set) var working = false
    private(set) var closed = false
    private let begin: () -> UUID?
    private let end: (UUID) -> Void

    init(begin: @escaping () -> UUID?, end: @escaping (UUID) -> Void) {
        self.begin = begin; self.end = end
    }

    func start(guestID: String, isContainer: Bool) -> Bool {
        guard !closed, !working, guestID == "com.burbn.instagram", isContainer else { return false }
        if lease == nil { lease = begin() }
        guard lease != nil else { return false }
        working = true
        return true
    }

    func finish(retainForConfirmation: Bool) {
        guard working else { return }
        working = false
        if closed || !retainForConfirmation { release() }
    }

    func cancelPreview() {
        guard !working else { return }
        release()
    }

    func close() {
        closed = true
        if !working { release() }
    }

    private func release() {
        guard let owned = lease else { return }
        lease = nil
        end(owned)
    }
}

@_silgen_name("MirsaHostHomeDupFD")
private func quarantineUI55HostFD() -> Int32
@_silgen_name("MirsaHostHomePath")
private func quarantineUI55HostPath() -> UnsafePointer<CChar>?

// This metadata reader never creates paths and never follows guest symlinks.
enum MirsaIGQuarantineInput55 {
    static func roots() throws -> (String, String, Int32) {
        guard let pointer = quarantineUI55HostPath() else { throw MirsaIGQuarantine.Failure("Captured host root unavailable") }
        let host = String(cString: pointer)
        let fd = quarantineUI55HostFD()
        guard fd >= 0 else { throw MirsaIGQuarantine.Failure("Captured host descriptor unavailable") }
        return (host, host + "/Library/Application Support/AirCardApps/Container/Data/com.burbn.instagram", fd)
    }

    static func directory(_ base: Int32, _ path: String) throws -> Int32 {
        var fd = dup(base)
        guard fd >= 0 else { throw MirsaIGQuarantine.Failure("Cannot duplicate host descriptor") }
        do {
            for part in path.split(separator: "/") {
                let next = openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw MirsaIGQuarantine.Failure("Notes directory unavailable or unsafe") }
                close(fd); fd = next
            }
            return fd
        } catch { close(fd); throw error }
    }

    static func preview(reportName: String?) throws -> (MirsaIGQuarantine, MirsaIGQuarantine.Preview) {
        let (host, guest, fd) = try roots(); defer { close(fd) }
        guard let reportName, reportName.hasPrefix("notes-probe-"), !reportName.contains("/") else {
            throw MirsaIGQuarantine.Failure("Complete the one-run Notes metadata probe before reviewing a new quarantine.")
        }
        let reports = try directory(fd, "Documents/Diagnostics"); defer { close(reports) }
        let report = openat(reports, reportName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard report >= 0 else { throw MirsaIGQuarantine.Failure("Private host probe report unavailable") }
        defer { close(report) }
        let proof = try MirsaIGQuarantine.completedDiagnostic(canonicalHostHome: host,
            actualInstagramData: guest, completedDiagnosticFD: report, trustedHostReportName: reportName)
        let backend = try MirsaIGQuarantine(canonicalHostHome: host, actualInstagramData: guest, proof: proof)
        let guestFD = try directory(fd, String(guest.dropFirst(host.count + 1))); defer { close(guestFD) }
        var paths: [String] = []
        var count = 0
        let start = ProcessInfo.processInfo.systemUptime
        for parent in ["Library/Application Support", "Library/Caches"] {
            let parentFD: Int32
            do { parentFD = try directory(guestFD, parent) }
            catch { continue }
            defer { close(parentFD) }
            guard let stream = fdopendir(dup(parentFD)) else { throw MirsaIGQuarantine.Failure("Cannot list Notes metadata") }
            defer { closedir(stream) }
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    guard errno == 0 else { throw MirsaIGQuarantine.Failure("Notes metadata listing failed") }
                    break
                }
                count += 1
                guard count <= 10000, ProcessInfo.processInfo.systemUptime - start < 3 else {
                    throw MirsaIGQuarantine.Failure("Metadata preview limit reached. Nothing changed.")
                }
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
                }
                guard !name.isEmpty, name.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { continue }
                let account = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard account >= 0 else { continue }
                let notes = openat(account, "Notes", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                close(account)
                if notes >= 0 { close(notes); paths.append(parent + "/" + name + "/Notes") }
                guard paths.count <= 8 else { throw MirsaIGQuarantine.Failure("Too many Notes folders for one bounded preview. Nothing changed.") }
            }
        }
        return (backend, try backend.preview(exactRelativePaths: paths, includeWholeCaches: true))
    }

    static func recovery() throws -> (MirsaIGQuarantine, MirsaIGQuarantine.RecoveryListing) {
        let (host, guest, fd) = try roots(); defer { close(fd) }
        let backend = try MirsaIGQuarantine(recoveringHostHome: host, actualInstagramData: guest)
        return (backend, try backend.listRestorable())
    }
}

