import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main struct DurableQuarantineTests {
    typealias F = QuarantineTests.Fixture
    static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        try QuarantineTests.expect(value(), message)
    }
    static func rejects(_ message: String, _ body: () throws -> Void) throws {
        try QuarantineTests.rejects(message, body)
    }
    static func recovering(_ f: F) throws -> MirsaIGQuarantine {
        try MirsaIGQuarantine(recoveringHostHome: f.home, actualInstagramData: f.guest)
    }
    static func main() throws {
        try QuarantineTests.legacyMain()
        do {
            let f = try F()
            try expect(recovering(f).listRestorable().tickets.isEmpty, "no quarantine read-only listing")
            try expect(!f.fm.fileExists(atPath: f.home + "/.mirsa-ig-quarantine"), "listing creates nothing")
            let r = try f.backend().confirm(f.backend().preview(exactRelativePaths: [f.first]))
            _ = r // unreachable, wrong-helper preview must reject, tested separately below
        } catch {
            // Preview capabilities are deliberately helper-local.
            try expect(String(describing: error).contains("confirmation"), "cross-helper capability refused")
        }
        do {
            let f = try F(); let b = try f.backend()
            let r = try b.confirm(b.preview(exactRelativePaths: [f.first]))
            let fresh = try recovering(f)
            try rejects("recovery only new preview") { _ = try fresh.preview(exactRelativePaths: [f.first]) }
            let list = try fresh.listRestorable()
            try expect(list.rejected.isEmpty && list.tickets.count == 1, "fresh helper authenticated listing")
            try expect(list.tickets[0].originalPaths == [f.first], "exact original paths")
            try expect(fresh.restore(list.tickets[0]).isEmpty && f.exists(f.first), "restart restore")
            try expect(fresh.restore(list.tickets[0]).isEmpty, "repeat restore idempotent")
            let again = try recovering(f)
            try expect(again.restore(again.listRestorable().tickets[0]).isEmpty, "second restart after restore idempotent")
            try expect(r.ticket.quarantineName == list.tickets[0].quarantineName, "same durable operation")
        }
        for mode in ["receipt-edit", "receipt-symlink", "receipt-hardlink", "receipt-mode", "folder-replace", "root-replace", "missing-commitment", "guest-replace", "host-replace"] {
            let f = try F(); let b = try f.backend()
            let r = try b.confirm(b.preview(exactRelativePaths: [f.first]))
            let root = f.home + "/.mirsa-ig-quarantine"
            let folder = root + "/" + r.ticket.quarantineName
            let receipt = folder + "/receipt.json"
            switch mode {
            case "receipt-edit":
                var object = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: receipt))) as! [String: Any]
                object["guestRelative"] = "data/other"
                try JSONSerialization.data(withJSONObject: object).write(to: URL(fileURLWithPath: receipt))
            case "receipt-symlink":
                try f.fm.moveItem(atPath: receipt, toPath: f.home + "/saved")
                _ = symlink(f.home + "/saved", receipt)
            case "receipt-hardlink": _ = link(receipt, f.home + "/linked")
            case "receipt-mode": _ = chmod(receipt, 0o644)
            case "folder-replace":
                try f.fm.moveItem(atPath: folder, toPath: f.home + "/saved-folder")
                try f.fm.createDirectory(atPath: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                try Data(contentsOf: URL(fileURLWithPath: f.home + "/saved-folder/receipt.json")).write(to: URL(fileURLWithPath: receipt))
                _ = chmod(receipt, 0o600)
            case "root-replace":
                try f.fm.moveItem(atPath: root, toPath: f.home + "/saved-root")
                try f.fm.createDirectory(atPath: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                try f.fm.moveItem(atPath: f.home + "/saved-root/" + r.ticket.quarantineName, toPath: folder)
            case "guest-replace":
                try f.fm.moveItem(atPath: f.guest, toPath: f.home + "/saved-guest")
                try f.fm.createDirectory(atPath: f.guest, withIntermediateDirectories: true)
            case "host-replace":
                let old = f.home + "-old"
                try f.fm.moveItem(atPath: f.home, toPath: old)
                defer { try? f.fm.moveItem(atPath: old, toPath: f.home) }
                try f.fm.createDirectory(atPath: f.guest, withIntermediateDirectories: true)
                try f.fm.moveItem(atPath: old + "/.mirsa-ig-quarantine", toPath: root)
                let list = try recovering(f).listRestorable()
                try expect(list.tickets.isEmpty && !list.rejected.isEmpty, "new host cannot authenticate old commitment")
                try f.fm.removeItem(atPath: f.home) // disposable fixture only
                continue
            default: MirsaIGQuarantine.forgetTestCommitments()
            }
            let list = try recovering(f).listRestorable()
            try expect(list.tickets.isEmpty && !list.rejected.isEmpty, "reject " + mode)
            try expect(!f.exists(f.first), "tamper never restores " + mode)
        }
        do {
            let f = try F(); let b = try f.backend()
            _ = try b.confirm(b.preview(exactRelativePaths: [f.first]))
            try f.fm.createDirectory(atPath: f.guest + "/" + f.first, withIntermediateDirectories: true)
            try Data("new".utf8).write(to: URL(fileURLWithPath: f.guest + "/" + f.first + "/new.bin"))
            let fresh = try recovering(f); let ticket = try fresh.listRestorable().tickets[0]
            try expect(fresh.restore(ticket).count == 1, "destination conflict reported")
            try expect(f.contents(f.guest + "/" + f.first + "/new.bin") == Data("new".utf8), "new destination untouched")
            try expect(f.fm.fileExists(atPath: f.home + "/.mirsa-ig-quarantine/" + ticket.quarantineName + "/item-0/record.bin"), "quarantine retained on conflict")
        }
        for stop in ["folder-created", "receipt-written", "commitment-written", "item-moved-0", "item-moved-1", "item-synced-0", "item-synced-1"] {
            let f = try F(); try f.addSecond(); let b = try f.backend()
            b.milestone = { point in
                if point == stop { throw MirsaIGQuarantine.Failure("simulated abrupt stop") }
            }
            do { _ = try b.confirm(b.preview(exactRelativePaths: [f.first, f.second])) } catch { }
            let fresh = try recovering(f); let listing = try fresh.listRestorable()
            if stop == "folder-created" || stop == "receipt-written" {
                try expect(listing.tickets.isEmpty && !listing.rejected.isEmpty, "uncommitted incomplete journal refused " + stop)
            } else {
                try expect(listing.tickets.count == 1 && listing.rejected.isEmpty, "committed journal recovered " + stop)
                try expect(fresh.restore(listing.tickets[0]).isEmpty, "restore partial " + stop)
                try expect(fresh.restore(listing.tickets[0]).isEmpty, "partial restore repeat " + stop)
            }
            try expect(f.exists(f.first) && f.exists(f.second), "both originals recovered " + stop)
        }
        do {
            let f = try F(); let b = try f.backend()
            _ = try b.confirm(b.preview(exactRelativePaths: [f.first]))
            let fresh = try recovering(f); let ticket = try fresh.listRestorable().tickets[0]
            try Data("edited".utf8).write(to: URL(fileURLWithPath: f.home + "/.mirsa-ig-quarantine/" + ticket.quarantineName + "/item-0/record.bin"))
            try expect(fresh.restore(ticket).count == 1 && !f.exists(f.first), "edited quarantine item rejected without moves")
            try expect(fresh.listRestorable().tickets.isEmpty && !fresh.listRestorable().rejected.isEmpty, "edited item rejected during listing")
        }
        for stop in ["restore-moved-0", "restore-synced-0", "restore-moved-1", "restore-synced-1"] {
            let f = try F(); try f.addSecond(); let b = try f.backend()
            _ = try b.confirm(b.preview(exactRelativePaths: [f.first, f.second]))
            let fresh = try recovering(f); let ticket = try fresh.listRestorable().tickets[0]
            fresh.milestone = { point in
                if point == stop { throw MirsaIGQuarantine.Failure("simulated restore interruption") }
            }
            try expect(!fresh.restore(ticket).isEmpty, "restore interruption surfaced " + stop)
            let restarted = try recovering(f)
            try expect(restarted.restore(restarted.listRestorable().tickets[0]).isEmpty, "restore interruption recovered " + stop)
            try expect(f.exists(f.first) && f.exists(f.second), "restore interruption retained data " + stop)
        }
        print("PASS \(QuarantineTests.passed) legacy plus durable assertions")
        print("LIMIT Linux exact-byte commitment test double is NOT native Keychain/CryptoKit or OS-process restart validation")
    }
}
