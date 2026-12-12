import Foundation
import CryptoKit
import UIKit
import Darwin

/// One-time, local-only receiver for the a-Shell installer (m.py, 2.9.8).
///
/// The installer signs Mirsa itself. Before signing it places a fresh random 32-byte
/// key, a random 64-hex handoff ID, an expiry and the exact target identity into
/// `MirsaInstallHandoff.plist` at the root of the app bundle (sealed by the code
/// signature). After iOS confirms the install it writes ONLY ciphertext into this
/// app's own container over the paired device connection (house_arrest), at
/// `Library/Application Support/MirsaInstallHandoff/inbox.json`. Neither location
/// alone reveals anything; no network, URL, clipboard or Documents path is used.
///
/// On the first foreground launch Mirsa:
///  1. checks the bound identity against its own runtime signing entitlements,
///     the expiry window and that this handoff ID was never consumed;
///  2. opens the AES-256-GCM envelope (key = HKDF-SHA256 of the bundle key);
///  3. stores the Apple developer session ONLY through the existing checked,
///     device-only Keychain item (`MirsaTokenHandoffKeychain`, access group =
///     application identifier), marking the ID consumed in the same atomic save.
///     Activation still requires the Rust bridge to validate the session with
///     Apple (`MirsaTokenHandoff.foregrounded()`), exactly like a normal restore;
///  4. installs the RemotePairing file only when no pairing file exists yet;
///  5. removes the inbox. Plaintext, keys and tokens are never logged or shown.
@MainActor
final class MirsaInstallHandoff {
    static let shared = MirsaInstallHandoff()
    static let bundleFileName = "MirsaInstallHandoff.plist"
    static let domain = "MirsaInstallHandoff/v1"
    static let inboxLimit = 262_144
    static let maximumLifetime: UInt64 = 1800

    enum Failure: Error { case invalid, expired, identity, consumed, storage, inactive }

    struct Binding: Equatable {
        let handoffID: String
        let key: Data
        let createdAt: UInt64
        let expiresAt: UInt64
        let bundleID: String
        let teamID: String
        let applicationIdentifier: String

        var aad: Data {
            Data(([MirsaInstallHandoff.domain, handoffID, String(createdAt), String(expiresAt),
                   bundleID, teamID, applicationIdentifier].joined(separator: "\n") + "\n").utf8)
        }
        var consumedMarker: String { "install1-" + handoffID }

        static func parse(_ plist: Data) throws -> Binding {
            guard plist.count <= 4096,
                  let d = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
                  Set(d.keys) == ["v", "handoff_id", "key", "created_at", "expires_at", "bundle_id", "team_id", "application_identifier"],
                  (d["v"] as? Int) == 1,
                  let id = d["handoff_id"] as? String, MirsaInstallHandoff.isHex64(id),
                  let key = d["key"] as? Data, key.count == 32,
                  let created = (d["created_at"] as? NSNumber)?.uint64Value,
                  let expires = (d["expires_at"] as? NSNumber)?.uint64Value,
                  expires > created, expires - created <= MirsaInstallHandoff.maximumLifetime,
                  let bundle = d["bundle_id"] as? String, let team = d["team_id"] as? String,
                  let app = d["application_identifier"] as? String,
                  [bundle, team, app].allSatisfy(MirsaInstallHandoff.isIdentifier),
                  app == team + "." + bundle else { throw Failure.invalid }
            return Binding(handoffID: id, key: key, createdAt: created, expiresAt: expires,
                           bundleID: bundle, teamID: team, applicationIdentifier: app)
        }
    }

    struct Payload: Equatable {
        let pairing: Data?
        let session: String?
    }

    private var clock: () -> UInt64 = { UInt64(Date().timeIntervalSince1970) }
    private(set) var running = false

    nonisolated static func isHex64(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    nonisolated static func isIdentifier(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 255 && s.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 46 || $0 == 45 }
    }

    // MARK: Pure crypto (shared with tests/MirsaInstallHandoffTests.swift and the Python producer vector)

    nonisolated static func derivedKey(_ binding: Binding) throws -> SymmetricKey {
        guard let salt = hexData(binding.handoffID) else { throw Failure.invalid }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: binding.key), salt: salt,
                                      info: Data((domain + "/key").utf8), outputByteCount: 32)
    }

    nonisolated static func hexData(_ hex: String) -> Data? {
        guard hex.utf8.count % 2 == 0 else { return nil }
        var out = Data(); var it = hex.utf8.makeIterator()
        func v(_ c: UInt8) -> UInt8? { switch c { case 48...57: c - 48; case 97...102: c - 87; default: nil } }
        while let a = it.next(), let b = it.next() { guard let x = v(a), let y = v(b) else { return nil }; out.append(x << 4 | y) }
        return out
    }

    /// Strict inbox parse + AEAD open. Any deviation fails closed with no state change.
    nonisolated static func open(inbox: Data, binding: Binding, now: UInt64) throws -> Payload {
        guard now >= binding.createdAt &- 30, now < binding.expiresAt else { throw Failure.expired }
        guard inbox.count <= inboxLimit,
              let o = try JSONSerialization.jsonObject(with: inbox) as? [String: Any],
              Set(o.keys) == ["v", "handoff_id", "nonce", "ciphertext", "tag"], (o["v"] as? Int) == 1,
              o["handoff_id"] as? String == binding.handoffID,
              let n = (o["nonce"] as? String).flatMap({ Data(base64Encoded: $0) }), n.count == 12,
              let c = (o["ciphertext"] as? String).flatMap({ Data(base64Encoded: $0) }), !c.isEmpty, c.count <= 196_608,
              let t = (o["tag"] as? String).flatMap({ Data(base64Encoded: $0) }), t.count == 16 else { throw Failure.invalid }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: n), ciphertext: c, tag: t)
        let plain = try AES.GCM.open(box, using: derivedKey(binding), authenticating: binding.aad)
        guard let p = try JSONSerialization.jsonObject(with: plain) as? [String: Any], (p["v"] as? Int) == 1,
              Set(p.keys).isSubset(of: ["v", "pairing", "session"]) else { throw Failure.invalid }
        var pairing: Data?
        if let raw = p["pairing"] {
            guard let b64 = raw as? String, let data = Data(base64Encoded: b64), data.count <= 65_536,
                  validRemotePairing(data) else { throw Failure.invalid }
            pairing = data
        }
        var session: String?
        if let raw = p["session"] {
            guard let s = raw as? String, s.utf8.count <= MirsaTokenHandoffWire.payloadLimit else { throw Failure.invalid }
            session = s
        }
        guard pairing != nil || session != nil else { throw Failure.invalid }
        return Payload(pairing: pairing, session: session)
    }

    /// Exactly the RemotePairing host record a-Shell exports for apps (no lockdown record).
    nonisolated static func validRemotePairing(_ data: Data) -> Bool {
        guard let d = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              Set(d.keys) == ["public_key", "private_key", "identifier", "alt_irk"],
              (d["public_key"] as? Data)?.count == 32, (d["private_key"] as? Data)?.count == 32,
              (d["alt_irk"] as? Data)?.count == 16,
              let ident = d["identifier"] as? String, !ident.isEmpty, ident.utf8.count <= 1024 else { return false }
        return true
    }

    // MARK: Device side

    private var inboxDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MirsaInstallHandoff", isDirectory: true)
    }

    private func readInbox() throws -> Data? {
        let url = inboxDirectory.appendingPathComponent("inbox.json")
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw Failure.storage }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              st.st_size > 0, st.st_size <= off_t(Self.inboxLimit) else { throw Failure.invalid }
        var data = Data(count: Int(st.st_size))
        let n = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
        guard n == data.count else { throw Failure.storage }
        return data
    }

    private func removeInbox() {
        let dir = inboxDirectory
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("inbox.json"))
        try? FileManager.default.removeItem(at: dir)
    }

    /// Foreground only. Safe to call on every activation; does nothing without both halves.
    func consumeIfPresent() async {
        guard !running, MirsaTokenHandoff.enabled, !AppsStore.isSetupMode,
              UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable,
              let url = Bundle.main.url(forResource: "MirsaInstallHandoff", withExtension: "plist"),
              let plist = try? Data(contentsOf: url) else { return }
        running = true; defer { running = false }
        guard let inbox = try? readInbox() else { return }
        do {
            let binding = try Binding.parse(plist)
            let identity = try MirsaTokenHandoff.runtimeIdentity()
            guard identity.bundleID == binding.bundleID, identity.teamID == binding.teamID,
                  identity.applicationIdentifier == binding.applicationIdentifier else { throw Failure.identity }
            let payload = try Self.open(inbox: inbox, binding: binding, now: clock())
            // Session first: the checked Keychain save also records the consumed ID atomically.
            try MirsaTokenHandoff.shared.persistInstallerSession(payload.session, consumedID: binding.consumedMarker)
            if let pairing = payload.pairing { installPairingIfAbsent(pairing) }
            removeInbox()
            NSLog("[mirsa-install-handoff] stage=consumed pairing=%d session=%d",
                  payload.pairing == nil ? 0 : 1, payload.session == nil ? 0 : 1)
        } catch Failure.consumed {
            removeInbox() // Replay of an already consumed handoff: drop it, change nothing.
        } catch Failure.expired {
            removeInbox()
            NSLog("[mirsa-install-handoff] stage=expired")
        } catch {
            // Fixed stage only; never the error text (it could quote input).
            removeInbox()
            NSLog("[mirsa-install-handoff] stage=rejected")
        }
    }

    private func installPairingIfAbsent(_ data: Data) {
        let fm = FileManager.default
        let existing = PairingController.pairingFilePath()
        if let size = (try? fm.attributesOfItem(atPath: existing)[.size] as? Int), size > 0 { return }
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        for name in ["aircard_pairing.plist", "airlift_pairing.plist"] {
            let url = docs.appendingPathComponent(name)
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        PairingController.customPairingFilePath = docs.appendingPathComponent("aircard_pairing.plist").path
    }
}
