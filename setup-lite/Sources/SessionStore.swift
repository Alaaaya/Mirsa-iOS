import Foundation
import Security

/// Keychain access in the shared group (TEAM.com.alaa.mirsa.shared). No silent fallback.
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

    static func verifyGroup() throws {
        guard let g = group else { throw SetupError.msg("ما لقينا Team ID في ملف التوقيع") }
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: "kv.lite.probe", kSecAttrAccessGroup as String: g,
            kSecValueData as String: Data("1".utf8),
        ]
        SecItemDelete(probe as CFDictionary)
        let st = SecItemAdd(probe as CFDictionary, nil)
        SecItemDelete(probe as CFDictionary)
        guard st == errSecSuccess else { throw SetupError.msg("مجموعة Keychain المشتركة غير متاحة (\(st))") }
    }

    static func get(_ key: String) -> String? {
        guard let g = group else { return nil }
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: key, kSecAttrAccessGroup as String: g,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    static func set(_ key: String, _ value: String?) -> Bool {
        guard let g = group else { return false }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: key, kSecAttrAccessGroup as String: g,
        ]
        SecItemDelete(base as CFDictionary)
        guard let v = value, !v.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(v.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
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
