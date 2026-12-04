import Foundation
import Security

/// Keychain access in the authorized shared group, with existing Setup storage preserved.
enum SessionStore {
    static let service = "com.aircard.sideloader"
    static let sessionKey = "kv.mirsa.session.v1"
    static let mainBundle = "com.alaa.mirsa"

    private static var profileEntitlements: [String: Any]? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let s = String(data: data, encoding: .isoLatin1),
              let a = s.range(of: "<?xml"), let b = s.range(of: "</plist>") else { return nil }
        let xml = Data(String(s[a.lowerBound..<b.upperBound]).utf8)
        return try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any]
    }
    /// TeamIdentifier from the embedded profile.
    static var teamID: String? { (profileEntitlements?["TeamIdentifier"] as? [String])?.first }
    /// ApplicationIdentifierPrefix from the profile (may differ from team ID).
    static var prefix: String? { (profileEntitlements?["ApplicationIdentifierPrefix"] as? [String])?.first }
    static var group: String? { prefix.map { $0 + ".com.alaa.mirsa.shared" } }

    private static func probeGroup(_ g: String) -> Bool {
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: "kv.setup.probe", kSecAttrAccessGroup as String: g,
            kSecValueData as String: Data("1".utf8),
        ]
        SecItemDelete(probe as CFDictionary)
        let st = SecItemAdd(probe as CFDictionary, nil)
        SecItemDelete(probe as CFDictionary)
        return st == errSecSuccess
    }

    /// Shared group is optional: used only when the signing profile actually grants it.
    static let sharedUsable: Bool = group.map(probeGroup) ?? false

    /// The group iOS assigns to an add with no explicit group (the original default group).
    /// Discovered with a unique non-secret probe item, then removed by its explicit returned group and
    /// unique account. Cached. nil means no default group: never inferred, never wildcard.
    static let defaultGroup: String? = {
        let acct = "kv.setup.defaultprobe." + UUID().uuidString
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecAttrAccount as String: acct, kSecValueData as String: Data("1".utf8),
                                  kSecReturnAttributes as String: true]
        var out: AnyObject?
        guard SecItemAdd(add as CFDictionary, &out) == errSecSuccess,
              let g = (out as? [String: Any])?[kSecAttrAccessGroup as String] as? String, !g.isEmpty else { return nil }
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                       kSecAttrAccount as String: acct, kSecAttrAccessGroup as String: g] as CFDictionary)
        return g
    }()

    /// Every query names ONE explicit access group, so nothing ever touches another group.
    private static func query(_ key: String, shared: Bool) -> [String: Any]? {
        let g: String?
        if shared { g = sharedUsable ? group : nil } else { g = defaultGroup }
        guard let g else { return nil }
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: key, kSecAttrAccessGroup as String: g]
    }

    private static func read(_ key: String, shared: Bool) -> String? {
        guard var q = query(key, shared: shared) else { return nil }
        q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static let writeLock = NSRecursiveLock()

    /// Serialized update-then-add. A failed write leaves the previous value untouched.
    private static func write(_ key: String, _ value: String?, shared: Bool) -> Bool {
        writeLock.lock(); defer { writeLock.unlock() }
        guard let base = query(key, shared: shared) else { return false }
        guard let v = value, !v.isEmpty else {
            let st = SecItemDelete(base as CFDictionary)
            return st == errSecSuccess || st == errSecItemNotFound
        }
        let data = Data(v.utf8)
        let st = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if st == errSecSuccess { return true }
        guard st == errSecItemNotFound else { return false }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let a = SecItemAdd(add as CFDictionary, nil)
        if a == errSecDuplicateItem { // lost a race with another writer: update instead
            return SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess
        }
        return a == errSecSuccess
    }

    /// Shared first, then the old default group. A value found only in the old group is copied
    /// into the shared one (old copy is kept).
    static func get(_ key: String) -> String? {
        writeLock.lock(); defer { writeLock.unlock() }
        if let v = read(key, shared: true) { return v }
        guard let old = read(key, shared: false) else { return nil }
        if sharedUsable { _ = write(key, old, shared: true) }
        return old
    }

    /// Writes shared when usable and mirrors to the default group so old reads keep working.
    @discardableResult
    static func set(_ key: String, _ value: String?) -> Bool {
        writeLock.lock(); defer { writeLock.unlock() }
        let d = write(key, value, shared: false)
        if sharedUsable { return write(key, value, shared: true) || d }
        return d
    }

    // MARK: iSH handoff (schema 1)

    struct HandoffResult { var email: String; var sessionRestored: Bool }

    /// Scans Documents for .mirsa-handoff-<16hex>.plist. Validates schema, team, bundle, TTL <=1h (small future tolerance).
    /// Empty SPD => only the email is returned (never claims a login). Files are always deleted after reading.
    static func importHandoff() throws -> HandoffResult? {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let names = ((try? fm.contentsOfDirectory(atPath: docs.path)) ?? []).filter { isHandoffName($0) || $0 == "session-for-mirsa.plist" }
        var result: HandoffResult?
        var firstError: Error?
        for n in names {
            let url = docs.appendingPathComponent(n)
            defer { try? fm.removeItem(at: url) }
            do { if let r = try read(url), result == nil || r.sessionRestored { result = r } }
            catch { if firstError == nil { firstError = error } }
        }
        if result == nil, let e = firstError { throw e }
        return result
    }

    private static func isHandoffName(_ n: String) -> Bool {
        let p = ".mirsa-handoff-", x = ".plist"
        guard n.hasPrefix(p), n.hasSuffix(x), n.count == p.count + 16 + x.count else { return false }
        return n.dropFirst(p.count).dropLast(x.count).allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    private static func read(_ url: URL) throws -> HandoffResult? {
        let bad = SetupError.msg("ملف الجلسة غير صالح")
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard (attrs?[.type] as? FileAttributeType) == .typeRegular,
              let size = attrs?[.size] as? Int, size > 0, size <= 256 * 1024 else { throw bad }
        let data = try Data(contentsOf: url)
        guard let o = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { throw bad }
        let allowed: Set<String> = ["schema", "email", "spd", "team", "bundle", "created_at", "certificate"]
        guard Set(o.keys).isSubset(of: allowed), (o["schema"] as? Int) == 1,
              let team = o["team"] as? String, team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              let bundle = o["bundle"] as? String, bundle == Bundle.main.bundleIdentifier,
              let created = o["created_at"] as? Date,
              let email = o["email"] as? String, email.count <= 254, email.contains("@"),
              !email.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let spd = o["spd"] as? [String: Any] else { throw bad }
        let age = Date().timeIntervalSince(created)
        guard age <= 3600, age >= -300 else { throw SetupError.msg("جلسة التثبيت انتهت") }
        if let mine = teamID, mine != team { throw SetupError.msg("الجلسة لا تطابق الحساب") }
        if spd.isEmpty { return HandoffResult(email: email, sessionRestored: false) } // email prefill only
        let payload: [String: Any] = ["schema": 1, "email": email, "team": team, "created_at": Int(created.timeIntervalSince1970),
                                      "spd": try PropertyListSerialization.data(fromPropertyList: spd, format: .binary, options: 0).base64EncodedString()]
        let json = String(data: try JSONSerialization.data(withJSONObject: payload), encoding: .utf8)!
        try SideloadLite.restoreSession(json: json)
        return HandoffResult(email: email, sessionRestored: true)
    }
}
