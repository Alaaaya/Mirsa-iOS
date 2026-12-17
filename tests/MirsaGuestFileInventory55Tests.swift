import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main struct InventoryFixtures {
    static let fm = FileManager.default
    static func require(_ condition: @autoclosure () -> Bool, _ text: String) {
        if !condition() { fatalError(text) }
    }
    static func main() throws {
        require(geteuid() != 0, "permission fixtures must run as an unprivileged user")
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("inventory55-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let home = base.appendingPathComponent("home")
        let guest = home.appendingPathComponent("Library/Application Support/AirCardApps/Container/Data/com.test.app")
        try fm.createDirectory(at: guest, withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Library/Caches"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        let secret = "SECRET_FILE_CONTENTS_55"
        try secret.write(to: guest.appendingPathComponent("plain"), atomically: false, encoding: .utf8)
        try secret.write(to: guest.appendingPathComponent("Cookies"), atomically: false, encoding: .utf8)
        try secret.write(to: guest.appendingPathComponent("Preferences"), atomically: false, encoding: .utf8)
        let other = home.appendingPathComponent("Library/Application Support/AirCardApps/Container/Data/com.other.app")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try secret.write(to: other.appendingPathComponent("OTHER_GUEST_SECRET"), atomically: false, encoding: .utf8)
        for (name, target) in [("internal-link", "plain"), ("broken-link", "absent"),
                                ("external-link", base.path), ("sensitive-link", "auth_token=LINK_SECRET_55"),
                                ("long-link", String(repeating: "a", count: 100))] {
            try fm.createSymbolicLink(atPath: guest.appendingPathComponent(name).path, withDestinationPath: target)
        }
        // FIFO would block if a scanner attempted to inspect contents.
        require(mkfifo(guest.appendingPathComponent("pipe").path, 0o600) == 0, "FIFO")
        func export(_ limits: MirsaGuestFileInventory55.Limits = .init()) throws -> (URL, String, [[String: Any]]) {
            let url = try MirsaGuestFileInventory55.export(bundleID: "com.test.app", guestRoot: guest, trustedHome: home, limits: limits)
            let text = try String(contentsOf: url, encoding: .utf8)
            let rows = try text.split(separator: "\n").map {
                try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
            }
            return (url, text, rows)
        }
        let (url, text, rows) = try export()
        require(!text.contains(secret) && !text.contains("LINK_SECRET") && !text.contains("OTHER_GUEST_SECRET"), "secret leakage")
        require(!text.contains("Cookies") && !text.contains("Preferences"), "sensitive path leakage")
        let links = rows.filter { $0["type"] as? String == "symlink" }
        require(links.count == 5, "all link metadata retained")
        require(links.allSatisfy { $0["classification"] as? String == "target_metadata_unverified" }, "no unproven dangling claims")
        require(!text.contains("broken_link") && !text.contains(base.path), "relative paths and conservative labels")
        require(links.contains { $0["link_target"] as? String == "absent" }, "broken target text, not broken classification")
        var metadata = stat()
        require(lstat(url.path, &metadata) == 0 && metadata.st_mode & 0o777 == 0o600, "private output")
        let (second, _, _) = try export()
        require(url != second && fm.fileExists(atPath: url.path), "exclusive non overwriting UUID")
        var cap = MirsaGuestFileInventory55.Limits()
        cap.entries = 2
        let (_, _, capped) = try export(cap)
        require(capped.last?["truncated"] as? Bool == true, "entry truncation")
        require((capped.last?["truncated_reasons"] as? [String])?.contains("entry_limit") == true, "entry reason")
        cap = .init(); cap.linkBytes = 16
        let (_, limitedText, limited) = try export(cap)
        require(!limitedText.contains(String(repeating: "a", count: 100)), "link cap")
        require((limited.last?["truncated_reasons"] as? [String])?.contains("link_byte_limit") == true, "link reason")
        cap = .init(); cap.outputBytes = 2048
        let (smallURL, _, smallRows) = try export(cap)
        require((smallRows.last?["truncated_reasons"] as? [String])?.contains("output_byte_limit") == true, "output cap reason")
        let smallSize = try Data(contentsOf: smallURL).count
        require(smallSize <= 2048, "hard output cap including summary")
        let deep = guest.appendingPathComponent("deep/next/last")
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        cap = .init(); cap.depth = 1
        let (_, depthText, depthRows) = try export(cap)
        require(!depthText.contains("/deep/next"), "depth traversal cap")
        require((depthRows.last?["truncated_reasons"] as? [String])?.contains("depth_limit") == true, "depth reason")
        cap = .init(); cap.pathBytes = 20
        let (_, _, pathRows) = try export(cap)
        require((pathRows.last?["truncated_reasons"] as? [String])?.contains("path_byte_limit") == true, "path reason")
        cap = .init(); cap.seconds = 0.000000001
        let (_, _, timeRows) = try export(cap)
        require((timeRows.last?["truncated_reasons"] as? [String])?.contains("time_limit") == true, "time reason")
        let denied = guest.appendingPathComponent("denied")
        try fm.createDirectory(at: denied, withIntermediateDirectories: true)
        require(chmod(denied.path, 0) == 0, "deny chmod")
        let (_, _, deniedRows) = try export()
        require(chmod(denied.path, 0o700) == 0, "restore chmod")
        require(deniedRows.contains { ($0["path"] as? String)?.hasSuffix("/denied") == true &&
            $0["classification"] as? String == "permission_error" }, "permission is not missing or broken")
        do {
            _ = try MirsaGuestFileInventory55.export(bundleID: "../com.test.app", guestRoot: guest, trustedHome: home)
            fatalError("unsafe bundle ID accepted")
        } catch is MirsaGuestFileInventory55.Failure {}
        do {
            _ = try MirsaGuestFileInventory55.export(bundleID: "com.test.app", guestRoot: other, trustedHome: home)
            fatalError("wrong root accepted")
        } catch is MirsaGuestFileInventory55.Failure {}
        let vanish = guest.appendingPathComponent("vanish")
        try Data().write(to: vanish)
        MirsaGuestFileInventory55.beforeStat = { fd, name in
            if name == "vanish" { _ = unlinkat(fd, name, 0) }
        }
        let (_, _, vanished) = try export()
        MirsaGuestFileInventory55.beforeStat = nil
        require(vanished.contains { ($0["path"] as? String)?.hasSuffix("/vanish") == true &&
            $0["classification"] as? String == "vanished" && $0["errno"] as? Int == Int(ENOENT) }, "vanished regular errno")
        let race = guest.appendingPathComponent("race")
        let outside = base.appendingPathComponent("outside")
        try fm.createDirectory(at: race, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try secret.write(to: outside.appendingPathComponent("OUTSIDE_MARKER"), atomically: false, encoding: .utf8)
        MirsaGuestFileInventory55.beforeDirectoryOpen = { fd, name in
            if name == "race" {
                _ = unlinkat(fd, name, AT_REMOVEDIR)
                _ = symlinkat(outside.path, fd, name)
            }
        }
        let (_, raceText, raceRows) = try export()
        MirsaGuestFileInventory55.beforeDirectoryOpen = nil
        require(!raceText.contains("OUTSIDE_MARKER"), "nofollow race")
        require(raceRows.contains { ($0["path"] as? String)?.hasSuffix("/race") == true && $0["record"] as? String == "error" }, "race reported")
        // Ancestor symlinks must be rejected, even if the final guest directory is real.
        let alias = base.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: home)
        do {
            _ = try MirsaGuestFileInventory55.export(bundleID: "com.test.app",
                guestRoot: alias.appendingPathComponent("Library/Application Support/AirCardApps/Container/Data/com.test.app"),
                trustedHome: alias)
            fatalError("symlink home ancestor accepted")
        } catch is MirsaGuestFileInventory55.Failure {}
        let caches = home.appendingPathComponent("Library/Caches")
        try fm.removeItem(at: caches)
        try fm.createSymbolicLink(at: caches, withDestinationURL: outside)
        let (_, hostText, hostRows) = try export()
        require(!hostText.contains("OUTSIDE_MARKER"), "host root symlink not traversed")
        require(hostRows.contains { $0["path"] as? String == "Library/Caches" && $0["record"] as? String == "error" }, "host root error explicit")
        // Output ancestor symlink must not redirect output.
        try fm.moveItem(at: home.appendingPathComponent("Documents/Diagnostics"),
                        to: home.appendingPathComponent("Documents/SavedDiagnostics"))
        try fm.createSymbolicLink(at: home.appendingPathComponent("Documents/Diagnostics"), withDestinationURL: outside)
        do { _ = try export(); fatalError("symlink output accepted") }
        catch is MirsaGuestFileInventory55.Failure {}
        // Verify app bundle files (.app) are also included when present (all-target file list).
        try fm.removeItem(at: home.appendingPathComponent("Documents/Diagnostics"))
        try fm.createDirectory(at: home.appendingPathComponent("Documents/Diagnostics"), withIntermediateDirectories: true)
        let appDir = home.appendingPathComponent("Library/Application Support/AirCardApps/Container/Applications/com.beegram.app.app")
        let beeData = home.appendingPathComponent("Library/Application Support/AirCardApps/Container/Data/com.beegram.app")
        try fm.createDirectory(at: appDir.appendingPathComponent("Frameworks"), withIntermediateDirectories: true)
        try fm.createDirectory(at: beeData, withIntermediateDirectories: true)
        try Data("bin".utf8).write(to: appDir.appendingPathComponent("Beegram"))
        try Data("tweak".utf8).write(to: appDir.appendingPathComponent("Frameworks/CustomTweak.dylib"))
        let beeURL = try MirsaGuestFileInventory55.export(bundleID: "com.beegram.app", guestRoot: beeData, trustedHome: home)
        let beeText = try String(contentsOf: beeURL, encoding: .utf8)
        // JSON may escape path slashes on either platform. Assert decoded exact
        // file records, not an encoder-specific representation of the same path.
        let beeRows = try beeText.split(separator: "\n").map {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
        }
        let appPrefix = "Library/Application Support/AirCardApps/Container/Applications/com.beegram.app.app/"
        require(beeRows.contains { $0["path"] as? String == appPrefix + "Beegram" &&
            $0["type"] as? String == "file" }, "app bundle executable listed")
        require(beeRows.contains { $0["path"] as? String == appPrefix + "Frameworks/CustomTweak.dylib" &&
            $0["type"] as? String == "file" }, "app bundle framework listed")
        print("PASS real Swift metadata fixtures: internal/broken/external/sensitive links, FIFO, privacy, UUID, entry/link limits, vanished errno, traversal race, ancestor/output/host symlink rejection, output/time/depth/path caps, real permission failure, all-target app+data file list")
    }
}
