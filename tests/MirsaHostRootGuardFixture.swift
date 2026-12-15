#if MIRSA_HOST_ROOT_FIXTURE
// Standalone executable linked against the actual production Swift and C helper.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@_silgen_name("MirsaHostRootsCapture") private func capture(_ home: UnsafePointer<CChar>?, _ initial: UnsafePointer<CChar>?)
@_silgen_name("MirsaHostHomeDupFD") private func homeFD() -> Int32
@_silgen_name("MirsaHostHomePath") private func homePath() -> UnsafePointer<CChar>?
enum IPAEditorService { static func run(_ name: String, input: URL) throws {} }
@main struct HostRootGuardFixture {
    static func tryGuest(_ guest: URL) -> Bool {
        (try? Data(contentsOf: guest.appendingPathComponent("tmp/keep"))) == Data("guest".utf8) &&
        (try? Data(contentsOf: guest.appendingPathComponent("Library/Caches/keep"))) == Data("guest-cache".utf8)
    }
    static func main() throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let mode = CommandLine.arguments[2]
        let guest = home.appendingPathComponent("Library/Application Support/AirCardApps/Container/Data/guest")
        let tmp = home.appendingPathComponent("tmp")
        let cache = home.appendingPathComponent("Library/Caches")
        for dir in [tmp, cache, guest.appendingPathComponent("tmp"), guest.appendingPathComponent("Library/Caches")] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let guestMarker = guest.appendingPathComponent("tmp/keep")
        let cacheMarker = guest.appendingPathComponent("Library/Caches/keep")
        try Data("guest".utf8).write(to: guestMarker)
        try Data("guest-cache".utf8).write(to: cacheMarker)
        if mode == "parent-denied" {
            let parent = home.deletingLastPathComponent()
            try fm.setAttributes([.posixPermissions: 0o111], ofItemAtPath: parent.path)
            precondition(open(parent.path, O_RDONLY | O_DIRECTORY) == -1)
        }
        if mode == "invalid" { capture(nil, nil) }
        else { home.path.withCString { capture($0, $0) } }
        setenv("HOME", guest.path, 1)
        setenv("CFFIXED_USER_HOME", guest.path, 1)
        setenv("TMPDIR", guest.appendingPathComponent("tmp").path, 1)
        if mode == "invalid" {
            // A failed capture can never be retried after the environment swap.
            home.path.withCString { capture($0, $0) }
            precondition(homeFD() == -1 && homePath() == nil)
            precondition(MirsaManagedTmp.size() == 0 && MirsaManagedTmp.cleanNow() == 0)
            do { _ = try MirsaManagedTmp.begin("denied"); fatalError("invalid begin succeeded") } catch {}
        } else {
            let fd = homeFD(); precondition(fd >= 0); close(fd)
            precondition(String(cString: homePath()!) == home.path)
            precondition(MirsaManagedTmp.root.path == tmp.appendingPathComponent("mirsa-managed").path)
            let retry = try MirsaManagedTmp.begin("retry")
            try Data(count: 8).write(to: retry.appendingPathComponent("file"))
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: retry.path)
            MirsaManagedTmp.end(retry)
            precondition(fm.fileExists(atPath: retry.path) && MirsaManagedTmp.isActive(retry.path))
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: retry.path)
            MirsaManagedTmp.end(retry)
            precondition(!fm.fileExists(atPath: retry.path) && !MirsaManagedTmp.isActive(retry.path))
            let disposable = tmp.appendingPathComponent("old-owned.ipa")
            try Data(count: 91).write(to: disposable)
            let cleaned = MirsaContainerCleanup.scan(root: tmp, scope: .temporary, delete: true,
                cutoff: Date().addingTimeInterval(10), protectedPaths: [], now: Date().addingTimeInterval(20))
            precondition(cleaned.removed == 1 && !fm.fileExists(atPath: disposable.path))
            let active = try MirsaManagedTmp.begin("active")
            try Data(count: 123).write(to: active.appendingPathComponent("file"))
            _ = MirsaManagedTmp.sweep(maxAge: -1)
            precondition(fm.fileExists(atPath: active.path))
            MirsaManagedTmp.markServed(active, until: Date().addingTimeInterval(3600))
            _ = MirsaManagedTmp.sweep(maxAge: -1)
            precondition(fm.fileExists(atPath: active.path))
            do { _ = try MirsaManagedTmp.begin("guest", root: guest.appendingPathComponent("tmp")); fatalError("guest root allowed") } catch {}
            let link = tmp.appendingPathComponent("guest-link")
            try fm.createSymbolicLink(at: link, withDestinationURL: guest.appendingPathComponent("tmp"))
            do { _ = try MirsaManagedTmp.begin("link", root: link); fatalError("symlink allowed") } catch {}
            let measured = MirsaContainerCleanup.scan(root: guest.appendingPathComponent("tmp"), scope: .temporary, delete: true, cutoff: Date.distantFuture, protectedPaths: [])
            precondition(measured.bytes == 0 && measured.removed == 0)
            MirsaManagedTmp.end(active)
            precondition(!fm.fileExists(atPath: active.path))
            if mode == "tmp-replaced" {
                try fm.moveItem(at: tmp, to: home.appendingPathComponent("original-tmp"))
                try fm.createSymbolicLink(at: tmp, withDestinationURL: guest.appendingPathComponent("tmp"))
                precondition(MirsaContainerCleanup.hostRoot(0) == nil)
                precondition(MirsaManagedTmp.cleanNow() == 0 && MirsaManagedTmp.size() == 0)
                do { _ = try MirsaManagedTmp.begin("replaced"); fatalError("replaced tmp allowed") } catch {}
                precondition(tryGuest(guest))
                print("PASS captured-root guard \(mode)")
                return
            }
            // Swap the entire Library ancestry after capture. No guest cache traversal.
            try fm.moveItem(at: home.appendingPathComponent("Library"), to: home.appendingPathComponent("original-Library"))
            try fm.createSymbolicLink(at: home.appendingPathComponent("Library"), withDestinationURL: home.appendingPathComponent("original-Library/Application Support/AirCardApps/Container/Data/guest/Library"))
            precondition(MirsaContainerCleanup.hostRoot(1) == nil)
            precondition(MirsaManagedTmp.cleanNow() == 0)
            precondition(MirsaManagedTmp.size() == 0)
        }
        let moved = home.appendingPathComponent("original-Library/Application Support/AirCardApps/Container/Data/guest")
        let actualGuest = mode == "invalid" ? guest : moved
        let a = try Data(contentsOf: actualGuest.appendingPathComponent("tmp/keep"))
        precondition(a == Data("guest".utf8))
        let b = try Data(contentsOf: actualGuest.appendingPathComponent("Library/Caches/keep"))
        precondition(b == Data("guest-cache".utf8))
        print("PASS captured-root guard \(mode)")
    }
}

#endif
