import Foundation

/// One-time session handoff written by the iSH installer into this app's Documents
/// (`.mirsa-handoff-<16 hex>.plist`, via house_arrest, right after the update was
/// installed and confirmed). Every handoff file is read into memory and deleted
/// before anything is parsed: valid, invalid, stale and foreign files alike.
/// Contents are never logged.
///
/// Mirsa's sign-in restores its session from the Apple ID email and password in the
/// Keychain. The installer never sends the password, and Mirsa has no token login
/// yet, so a valid handoff only pre-fills the Apple ID through the same Keychain
/// item the normal sign-in writes (`appleid.email`). The session token (spd) is
/// validated and then dropped, never stored.
enum IshSessionHandoff {
    /// The iSH installer only writes a handoff when this marker is in the Mirsa binary.
    static let consumerMarker = "MIRSA_ISH_HANDOFF_CONSUMER_V1"
    static let maxBytes = 256 * 1024
    static let maxAge: TimeInterval = 60 * 60
    static let futureSkew: TimeInterval = 5 * 60
    static let noticeKey = "mirsa.ishHandoff.notice"

    enum Outcome: Equatable { case none, imported, invalid, stale, wrongTeam, wrongBundle }

    struct Payload: Equatable {
        let email: String
        let team: String
        let bundle: String
        let createdAt: Date
    }

    static func isHandoffName(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        // "", "mirsa-handoff-<hex>", "plist" | "partial"
        guard parts.count == 3, parts[0].isEmpty, parts[2] == "plist" || parts[2] == "partial" else { return false }
        let stem = parts[1]
        guard stem.hasPrefix("mirsa-handoff-") else { return false }
        let hex = stem.dropFirst("mirsa-handoff-".count)
        return hex.count == 16 && hex.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// Reads and deletes every handoff file. Returns the raw bytes of complete
    /// (`.plist`) files, newest name order irrelevant: more than one is invalid.
    static func takeAll(in documents: URL, fm: FileManager) -> [Data?] {
        guard let names = try? fm.contentsOfDirectory(atPath: documents.path) else { return [] }
        var taken: [Data?] = []
        for name in names where isHandoffName(name) {
            let url = documents.appendingPathComponent(name)
            var data: Data? = nil
            if name.hasSuffix(".plist"),
               let attrs = try? fm.attributesOfItem(atPath: url.path),
               attrs[.type] as? FileAttributeType == .typeRegular,
               let size = attrs[.size] as? NSNumber, size.intValue > 0, size.intValue <= maxBytes {
                data = try? Data(contentsOf: url, options: [.uncached])
            }
            // Delete immediately, before parsing, whatever it contained.
            try? fm.removeItem(at: url)
            if name.hasSuffix(".plist") { taken.append(data) }
        }
        return taken
    }

    static func parse(_ data: Data) -> Payload? {
        guard data.count <= maxBytes,
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = object as? [String: Any] else { return nil }
        let allowed: Set<String> = ["schema", "email", "spd", "team", "bundle", "created_at", "certificate"]
        guard Set(dict.keys).isSubset(of: allowed), dict["password"] == nil,
              (dict["schema"] as? NSNumber)?.intValue == 1,
              let email = dict["email"] as? String, email.count <= 254, email.contains("@"),
              !email.contains(where: { $0.isNewline }),
              let team = dict["team"] as? String, team.count == 10,
              team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              let bundle = dict["bundle"] as? String, !bundle.isEmpty, bundle.count <= 255,
              let createdAt = dict["created_at"] as? Date,
              dict["spd"] is [String: Any] else { return nil }
        return Payload(email: email, team: team, bundle: bundle, createdAt: createdAt)
    }

    static func validate(_ payload: Payload, ownTeam: String?, ownAppIDPrefix: String?,
                         ownBundle: String?, now: Date) -> Outcome {
        guard let ownTeam, payload.team == ownTeam, ownAppIDPrefix == nil || ownAppIDPrefix == ownTeam else { return .wrongTeam }
        guard let ownBundle, payload.bundle == ownBundle else { return .wrongBundle }
        let age = now.timeIntervalSince(payload.createdAt)
        guard age <= maxAge, age >= -futureSkew else { return .stale }
        return .imported
    }

    /// Pure core (unit-tested): take and delete every handoff, then import at most one.
    static func consume(documents: URL, ownTeam: String?, ownAppIDPrefix: String?, ownBundle: String?,
                        now: Date, fm: FileManager = .default, store: (Payload) -> Void) -> Outcome {
        let taken = takeAll(in: documents, fm: fm)
        guard !taken.isEmpty else { return .none }
        guard taken.count == 1, let data = taken[0], let payload = parse(data) else { return .invalid }
        let outcome = validate(payload, ownTeam: ownTeam, ownAppIDPrefix: ownAppIDPrefix, ownBundle: ownBundle, now: now)
        if outcome == .imported { store(payload) }
        return outcome
    }

    /// Signing team and application-identifier prefix from this copy's embedded profile.
    static func ownSigningIdentity(bundleURL: URL = Bundle.main.bundleURL) -> (team: String?, prefix: String?) {
        let url = bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard let data = try? Data(contentsOf: url),
              let s = String(data: data, encoding: .isoLatin1),
              let a = s.range(of: "<?xml"), let b = s.range(of: "</plist>"),
              let d = String(s[a.lowerBound..<b.upperBound]).data(using: .isoLatin1),
              let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return (nil, nil) }
        let team = (p["TeamIdentifier"] as? [String])?.first
        let appID = (p["Entitlements"] as? [String: Any])?["application-identifier"] as? String
        return (team, appID?.split(separator: ".").first.map(String.init))
    }

    /// First launch after an iSH update. Runs before any UI reads the Keychain.
    @discardableResult
    static func runAtLaunch(now: Date = Date()) -> Outcome {
        // Publishes the consumer marker (keeps the literal in the binary for the installer's check).
        UserDefaults.standard.set(consumerMarker, forKey: "mirsa.ishHandoff.consumer")
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return .none }
        let identity = ownSigningIdentity()
        let outcome = consume(documents: docs, ownTeam: identity.team, ownAppIDPrefix: identity.prefix,
                              ownBundle: Bundle.main.bundleIdentifier, now: now) { payload in
            // Same Keychain item the normal Apple sign-in writes. Never overwrite a saved login.
            if Keychain.get("appleid.email") == nil || Keychain.get("appleid.password") == nil {
                Keychain.set("appleid.email", payload.email)
                UserDefaults.standard.set(true, forKey: noticeKey)
            }
        }
        // Invalid or stale: the file is already deleted; the normal sign-in shows as usual.
        return outcome
    }

    static var showsNotice: Bool { UserDefaults.standard.bool(forKey: noticeKey) }
    static func clearNotice() { UserDefaults.standard.removeObject(forKey: noticeKey) }
}
