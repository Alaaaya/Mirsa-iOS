#if MIRSA_IG_REPAIR56_TESTS
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main
struct MirsaIGStorageRepair56Tests {
    static func setMTime(_ url: URL, epochSeconds: Int64) throws {
        var times = [
            timespec(tv_sec: time_t(epochSeconds), tv_nsec: 0),
            timespec(tv_sec: time_t(epochSeconds), tv_nsec: 0)
        ]
        let rc = url.path.withCString { utimensat(AT_FDCWD, $0, &times, AT_SYMLINK_NOFOLLOW) }
        precondition(rc == 0, "utimensat failed for \(url.path): errno=\(errno)")
    }

    static func writeFile(_ url: URL, contents: String = "data", mtime: Int64? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        if let mtime { try setMTime(url, epochSeconds: mtime) }
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ig-repair56-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let suiteName = "mirsa.igrepair56.test.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else { fatalError("Unable to create test UserDefaults") }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Exact Europe/Berlin target window: 2026-12-15 00:00:00 CET (UTC+1) .. < 2026-12-16 00:00:00 CET
        let window = MirsaIGStorageRepair56.berlinTargetWindowEpoch()
        let beforeMidnightCET = window.start - 1            // 2026-12-14 23:59:59 CET
        let justAfterMidnightCET = window.start + 1_800     // 2026-12-15 00:30:00 CET (still Dec 14 in UTC!)
        let middayCET = window.start + 43_200               // 2026-12-15 12:00:00 CET
        let atNextMidnightCET = window.endExclusive         // 2026-12-16 00:00:00 CET (excluded)

        let acct1 = "52490819561"
        let acct2 = "99001122"
        let appSupport = root.appendingPathComponent("Library/Application Support", isDirectory: true)
        let caches = root.appendingPathComponent("Library/Caches", isDirectory: true)

        // Step 0 fixtures: dynamic accounts, protected auth/keychain/cookies/prefs, prior quarantine, opaque vs known cache
        let inWindowKnown = appSupport.appendingPathComponent("\(acct1)/IGObjectDiskStorage/notes/note_archive.bin")
        let inWindowOpaque = appSupport.appendingPathComponent("\(acct1)/MiscData/opaque_state.dat")
        let acct2Candidate = appSupport.appendingPathComponent("\(acct2)/diskcache/entry.bin")
        let beforeWindow = appSupport.appendingPathComponent("\(acct1)/IGObjectDiskStorage/old.bin")
        let afterWindow = appSupport.appendingPathComponent("\(acct1)/IGObjectDiskStorage/new.bin")
        let nonNumeric = appSupport.appendingPathComponent("SharedConfig/cache.bin")
        let priorQuarantine = appSupport.appendingPathComponent("\(acct1)/Notes/direct_note_tray_items.plist.mirsa-quarantine-1797355150491")
        let protectedAuth = appSupport.appendingPathComponent("\(acct1)/auth_session_blob.db")
        let protectedCookies = appSupport.appendingPathComponent("\(acct1)/Cookies/binarycookies.dat")
        let protectedKeychain = appSupport.appendingPathComponent("\(acct1)/keychain_backup.plist")
        let protectedPrefs = appSupport.appendingPathComponent("\(acct1)/Preferences/settings.plist")
        let protectedToken = appSupport.appendingPathComponent("\(acct1)/oauth_token.json")
        let protectedCred = appSupport.appendingPathComponent("\(acct1)/credential_store.sqlite")
        let symlinkOutside = root.appendingPathComponent("outside_secret.txt")
        let symlinkInside = appSupport.appendingPathComponent("\(acct1)/IGObjectDiskStorage/symlinked.bin")

        try writeFile(inWindowKnown, contents: "notes-bin", mtime: justAfterMidnightCET)
        try writeFile(inWindowOpaque, contents: "opaque-1", mtime: middayCET)
        try writeFile(acct2Candidate, contents: "acct2-cache", mtime: middayCET)
        try writeFile(beforeWindow, contents: "old", mtime: beforeMidnightCET)
        try writeFile(afterWindow, contents: "new", mtime: atNextMidnightCET)
        try writeFile(nonNumeric, contents: "non-numeric", mtime: middayCET)
        try writeFile(priorQuarantine, contents: "prior-quarantine", mtime: middayCET)
        try writeFile(protectedAuth, contents: "auth", mtime: middayCET)
        try writeFile(protectedCookies, contents: "cookies", mtime: middayCET)
        try writeFile(protectedKeychain, contents: "keychain", mtime: middayCET)
        try writeFile(protectedPrefs, contents: "prefs", mtime: middayCET)
        try writeFile(protectedToken, contents: "token", mtime: middayCET)
        try writeFile(protectedCred, contents: "cred", mtime: middayCET)
        try writeFile(symlinkOutside, contents: "outside", mtime: middayCET)
        try fm.createSymbolicLink(at: symlinkInside, withDestinationURL: symlinkOutside)

        // Stage 1 / 2 / 3 directory fixtures (including "directory" non-match and "authDirect" protected exclusion)
        // Give them an out-of-window mtime so Step 0 tests are deterministic on any host run date.
        let s1Direct = appSupport.appendingPathComponent("\(acct1)/IGObjectDiskStorage/direct/item.bin")
        let s1Tray = appSupport.appendingPathComponent("\(acct1)/IGObjectDiskStorage/notes_tray/item.bin")
        let s1DirectoryNonMatch = appSupport.appendingPathComponent("\(acct1)/IGObjectDiskStorage/directory/keep.bin")
        let s1ProtectedDir = appSupport.appendingPathComponent("\(acct1)/IGObjectDiskStorage/authDirectSession/keep.bin")
        try writeFile(s1Direct, contents: "s1a", mtime: beforeMidnightCET)
        try writeFile(s1Tray, contents: "s1b", mtime: beforeMidnightCET)
        try writeFile(s1DirectoryNonMatch, contents: "keep-directory", mtime: beforeMidnightCET)
        try writeFile(s1ProtectedDir, contents: "keep-auth", mtime: beforeMidnightCET)

        let s3AccountDirect = caches.appendingPathComponent("\(acct1)/Direct/cached.dat")
        let s3TopDirect = caches.appendingPathComponent("IGDirect/cached2.dat")
        let s3ProtectedCache = caches.appendingPathComponent("authDirectCache/secret.dat")
        let s3ProtectedSession = caches.appendingPathComponent("com.apple.nsurlsessiond/session.db")
        try writeFile(s3AccountDirect, contents: "c1")
        try writeFile(s3TopDirect, contents: "c2")
        try writeFile(s3ProtectedCache, contents: "c-auth")
        try writeFile(s3ProtectedSession, contents: "c-session")

        // 1. Step 0 preview checks: read-only, timezone Berlin, protected excluded, opaque flagged, non-numeric excluded
        let preview0 = try MirsaIGStorageRepair56.previewStep0Candidates(guestRoot: root)
        precondition(preview0.windowDescription.contains("Europe/Berlin"))
        precondition(preview0.truncatedReason == nil)
        let dRels0 = Set(preview0.candidates.map(\.relativePath))
        precondition(dRels0 == Set([
            "Library/Application Support/\(acct1)/IGObjectDiskStorage/notes/note_archive.bin",
            "Library/Application Support/\(acct1)/MiscData/opaque_state.dat",
            "Library/Application Support/\(acct2)/diskcache/entry.bin"
        ]), "Expected exact 3 Step 0 candidates, got \(dRels0)")
        for item in preview0.candidates {
            precondition(item.modifiedBerlinText.contains("Europe/Berlin") && item.modifiedBerlinText.contains("2026-12-15"))
            if item.relativePath.contains("opaque_state.dat") {
                precondition(!item.knownCacheCandidate)
            } else {
                precondition(item.knownCacheCandidate)
            }
        }
        // Preview never moved or deleted any files
        precondition(fm.fileExists(atPath: inWindowOpaque.path) && fm.fileExists(atPath: inWindowKnown.path))
        print("PASS Step 0 preview: Berlin window, dynamic numeric accounts, protected exclusions, read-only")

        // 2. Step 0 truncation caps work honestly without throwing
        let capCandidates = try MirsaIGStorageRepair56.previewStep0Candidates(
            guestRoot: root,
            bounds: .init(maxEntries: 500, maxDepth: 16, maxCandidates: 1, maxSeconds: 4.0)
        )
        precondition(capCandidates.candidates.count == 1 && capCandidates.truncatedReason?.contains("Candidate limit") == true)
        var fakeTime = 100.0
        let capTime = try MirsaIGStorageRepair56.previewStep0Candidates(
            guestRoot: root,
            bounds: .init(maxEntries: 500, maxDepth: 16, maxCandidates: 50, maxSeconds: 1.0),
            monotonicClock: {
                let v = fakeTime
                fakeTime += 2.0
                return v
            }
        )
        precondition(capTime.truncatedReason?.contains("Time cap") == true)
        print("PASS Step 0 bounded listing truncation flags work honestly")

        // 3. Step 0 empty selection refuses to auto-rename timestamped files; protected paths also refused
        do {
            _ = try MirsaIGStorageRepair56.applyStep0(selectedRelativePaths: [], guestRoot: root, defaults: defaults)
            preconditionFailure("Empty Step 0 selection must throw")
        } catch MirsaIGStorageRepair56.RepairError.noSelectedFiles {}
        do {
            _ = try MirsaIGStorageRepair56.applyStep0(
                selectedRelativePaths: ["Library/Application Support/\(acct1)/auth_session_blob.db"],
                guestRoot: root, defaults: defaults
            )
            preconditionFailure("Protected auth path must throw")
        } catch MirsaIGStorageRepair56.RepairError.unsafePath {}
        do {
            _ = try MirsaIGStorageRepair56.applyStep0(
                selectedRelativePaths: ["Library/Application Support/\(acct1)/IGObjectDiskStorage/symlinked.bin"],
                guestRoot: root, defaults: defaults
            )
            preconditionFailure("Symlink path must throw")
        } catch MirsaIGStorageRepair56.RepairError.unsafePath {}
        do {
            _ = try MirsaIGStorageRepair56.applyStep0(
                selectedRelativePaths: ["Library/Application Support/\(acct1)/IGObjectDiskStorage/old.bin"],
                guestRoot: root, defaults: defaults
            )
            preconditionFailure("Out-of-window file must throw")
        } catch MirsaIGStorageRepair56.RepairError.outsideDateWindow {}

        // 4. Step 0 explicit selection renames ONLY selected file in-place, leaves opaque unselected file intact, restores cleanly
        let receipt0 = try MirsaIGStorageRepair56.applyStep0(
            selectedRelativePaths: ["Library/Application Support/\(acct1)/IGObjectDiskStorage/notes/note_archive.bin"],
            guestRoot: root, defaults: defaults, stampProvider: { 1000 }
        )
        precondition(receipt0.stage == .dateModifiedFiles && receipt0.entries.count == 1)
        precondition(!fm.fileExists(atPath: inWindowKnown.path))
        precondition(fm.fileExists(atPath: inWindowKnown.path + ".mirsa-igrepair56-s0-1000"))
        precondition(fm.fileExists(atPath: inWindowOpaque.path)) // Unselected opaque file preserved!
        precondition(fm.fileExists(atPath: priorQuarantine.path)) // Prior .54 quarantine preserved!
        let conflicts0 = try MirsaIGStorageRepair56.restoreReceipt(receipt0.id, guestRoot: root, defaults: defaults)
        precondition(conflicts0.isEmpty && fm.fileExists(atPath: inWindowKnown.path))
        print("PASS Step 0 explicit selection rename, opaque/protected preservation, and undo restore")

        // 5. Stage 1 preview & apply: matches direct/notes_tray, skips "directory" & "authDirectSession"
        let s1Preview = try MirsaIGStorageRepair56.previewCandidates(stage: .diskStorageSubdirs, guestRoot: root)
        precondition(Set(s1Preview) == Set([
            "Library/Application Support/\(acct1)/IGObjectDiskStorage/direct",
            "Library/Application Support/\(acct1)/IGObjectDiskStorage/notes_tray"
        ]), "Unexpected Stage 1 preview: \(s1Preview)")
        let receipt1 = try MirsaIGStorageRepair56.applyStage(.diskStorageSubdirs, guestRoot: root, defaults: defaults, stampProvider: { 2000 })
        precondition(receipt1.entries.count == 2)
        precondition(fm.fileExists(atPath: s1DirectoryNonMatch.path) && fm.fileExists(atPath: s1ProtectedDir.path))
        // Undo conflict check
        try writeFile(s1Direct, contents: "new-ig-file")
        let conflicts1 = try MirsaIGStorageRepair56.restoreReceipt(receipt1.id, guestRoot: root, defaults: defaults)
        precondition(conflicts1.count == 1 && fm.fileExists(atPath: s1Tray.path))
        precondition(fm.fileExists(atPath: appSupport.appendingPathComponent("\(acct1)/IGObjectDiskStorage/direct.mirsa-igrepair56-s1-2000").path))
        print("PASS Stage 1 exact token matching, partial conflict undo preservation")

        // 6. Stage 2 preview & apply: whole IGObjectDiskStorage
        let s2Preview = try MirsaIGStorageRepair56.previewCandidates(stage: .wholeDiskStorage, guestRoot: root)
        precondition(s2Preview == ["Library/Application Support/\(acct1)/IGObjectDiskStorage"])
        let receipt2 = try MirsaIGStorageRepair56.applyStage(.wholeDiskStorage, guestRoot: root, defaults: defaults, stampProvider: { 3000 })
        precondition(!fm.fileExists(atPath: appSupport.appendingPathComponent("\(acct1)/IGObjectDiskStorage").path))
        precondition(fm.fileExists(atPath: protectedAuth.path) && fm.fileExists(atPath: protectedKeychain.path) && fm.fileExists(atPath: protectedCookies.path) && fm.fileExists(atPath: protectedPrefs.path))
        let conflicts2 = try MirsaIGStorageRepair56.restoreReceipt(receipt2.id, guestRoot: root, defaults: defaults)
        precondition(conflicts2.isEmpty && fm.fileExists(atPath: appSupport.appendingPathComponent("\(acct1)/IGObjectDiskStorage").path))
        print("PASS Stage 2 whole IGObjectDiskStorage reversible rename and auth/keychain/cookies/prefs untouched")

        // 7. Stage 3 preview & apply: direct caches only (not authDirectCache or nsurlsessiond)
        let s3Preview = try MirsaIGStorageRepair56.previewCandidates(stage: .directCaches, guestRoot: root)
        precondition(Set(s3Preview) == Set([
            "Library/Caches/\(acct1)/Direct",
            "Library/Caches/IGDirect"
        ]), "Unexpected Stage 3 preview: \(s3Preview)")
        let receipt3 = try MirsaIGStorageRepair56.applyStage(.directCaches, guestRoot: root, defaults: defaults, stampProvider: { 4000 })
        precondition(receipt3.entries.count == 2)
        precondition(fm.fileExists(atPath: s3ProtectedCache.path) && fm.fileExists(atPath: s3ProtectedSession.path))
        let conflicts3 = try MirsaIGStorageRepair56.restoreReceipt(receipt3.id, guestRoot: root, defaults: defaults)
        precondition(conflicts3.isEmpty && fm.fileExists(atPath: s3AccountDirect.path) && fm.fileExists(atPath: s3TopDirect.path))
        print("PASS Stage 3 Direct cache scoping, exclusions, and undo restore")
    }
}
#endif
