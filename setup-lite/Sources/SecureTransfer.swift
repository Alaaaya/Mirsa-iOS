import Foundation
import Security
import CryptoKit
import Darwin

/// All import and install transitions share this lock. Native storage callbacks only read committed data.
enum SecureTransfer {
    private static let lock = NSRecursiveLock()
    private static var installing = false
    private static let service = "com.alaa.mirsa.setup.private-transfer.v1"
    private static let stateKey = "receiver"
    private static let importKey = "accepted"
    private static var failure: Error { SetupError.msg("تعذّر استلام الربط الآمن. ارجع لـ iSH وحاول النقل من جديد") }
    private static var directory: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MirsaSetupTransfer", isDirectory: true) }
    private static var runtime: URL { FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("MirsaSetupRuntime", isDirectory: true) }
    static var pairingPath: String { runtime.appendingPathComponent("pairing.plist").path }

    private static func query(_ account: String) throws -> [String: Any] {
        // An omitted-group probe can return the FIRST entitled group, including a shared one.
        // Require the concrete app-private group; never silently reuse SessionStore's shared group.
        guard let prefix = SessionStore.prefix,
              let bundle = Bundle.main.bundleIdentifier, bundle == "com.alaa.mirsa.setup",
              let group = SessionStore.defaultGroup,
              group == prefix + "." + bundle,
              group != SessionStore.group else { throw failure }
        return [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service,
                kSecAttrAccount as String:account, kSecAttrAccessGroup as String:group,
                kSecAttrSynchronizable as String:false]
    }
    private static func load(_ account: String) throws -> Data? {
        var q = try query(account); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw failure }; return data
    }
    private static func save(_ account: String, _ data: Data) throws {
        let q = try query(account)
        let attrs: [String: Any] = [kSecValueData as String:data, kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = q; attrs.forEach { add[$0.key] = $0.value }
            status = SecItemAdd(add as CFDictionary, nil)
            if status == errSecDuplicateItem { status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary) }
        }
        guard status == errSecSuccess else { throw failure }
    }
    private static func json(_ d: Data) throws -> [String: Any] {
        guard let o = try JSONSerialization.jsonObject(with:d) as? [String:Any] else { throw failure }; return o
    }
    private static func encode(_ o: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject:o, options:[.sortedKeys]) }
    private static func protectedDirectory(_ url: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath:url.path) {
            let a = try fm.attributesOfItem(atPath:url.path)
            guard a[.type] as? FileAttributeType == .typeDirectory else { throw failure }
        } else { try fm.createDirectory(at:url, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700, .protectionKey:FileProtectionType.complete]) }
        try fm.setAttributes([.posixPermissions:0o700,.protectionKey:FileProtectionType.complete],ofItemAtPath:url.path)
        var u = url; var values = URLResourceValues(); values.isExcludedFromBackup = true; try u.setResourceValues(values)
    }
    private static func readFile(_ url: URL, max: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw failure }; defer { close(fd) }
        var s = stat(); guard fstat(fd,&s) == 0, (s.st_mode & S_IFMT) == S_IFREG, s.st_size > 0, s.st_size <= max else { throw failure }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        let data = try handle.read(upToCount:max + 1) ?? Data()
        guard data.count == Int(s.st_size), data.count <= max else { throw failure }; return data
    }
    private static func accepted() throws -> [String: Any]? { try load(importKey).map(json) }
    static var canonicalPayload: String? {
        lock.lock(); defer { lock.unlock() }
        return (try? accepted())?["payload"] as? String
    }
    static var hasImport: Bool { canonicalPayload != nil }
    static var email: String? {
        guard let s = canonicalPayload else { return nil }; return (try? json(Data(s.utf8)))?["email"] as? String
    }
    /// No secrets leave the Keychain through this callback except native's explicitly requested payload.
    static func storageValue(_ key: String) -> String? { key == "setup.secure-transfer.v1" ? canonicalPayload : nil }

    static func refresh(startup: Bool = false) throws {
        lock.lock(); defer { lock.unlock() }
        guard !installing else { return }
        if startup { cleanupRuntimeLocked() }
        guard Bundle.main.bundleIdentifier == "com.alaa.mirsa.setup", let team = SessionStore.teamID, let prefix = SessionStore.prefix else { throw failure }
        try protectedDirectory(directory)
        let now = Int64(Date().timeIntervalSince1970)
        var state: [String:Any]?
        if let stored = try load(stateKey) { state = try json(stored) }
        if let state, let raw64 = state["raw"] as? String, let raw = Data(base64Encoded:raw64),
           let challenge = try? TransferCrypto.challenge(raw,team:team,prefix:prefix,now:now),
           (try accepted())?["consumed_nonce"] as? String != challenge["nonce"] as? String {
            let envelope = directory.appendingPathComponent("envelope.json")
            if FileManager.default.fileExists(atPath:envelope.path) {
                guard let k = state["key"] as? String, let key = Data(base64Encoded:k) else { throw failure }
                let payload = try TransferCrypto.open(envelope:readFile(envelope,max:3 * 1024 * 1024),raw:raw,privateKey:key,team:team,prefix:prefix,now:now)
                guard let profile = Bundle.main.path(forResource:"embedded",ofType:"mobileprovision"), let input = String(data:payload,encoding:.utf8) else { throw failure }
                let canonical = try SideloadLite.validateTransfer(json:input,profilePath:profile)
                _ = try TransferCrypto.challenge(raw,team:team,prefix:prefix,now:Int64(Date().timeIntervalSince1970))
                // ONE atomic Keychain mutation contains both the validated data and replay marker.
                guard let nonce = challenge["nonce"] as? String else { throw failure }
                try TransferCrypto.commit(payload:canonical,nonce:nonce,previous:load(importKey)) { try save(importKey,$0) }
                if let q = try? query(stateKey) { SecItemDelete(q as CFDictionary) }
                try? FileManager.default.removeItem(at:envelope)
                try? FileManager.default.removeItem(at:directory.appendingPathComponent("receiver.json"))
                // Only the two documented legacy pairing names, and only after validated commit.
                for name in ["aircard_pairing.plist","airlift_pairing.plist"] {
                    try? FileManager.default.removeItem(at:Pairing.docs.appendingPathComponent(name))
                }
                return
            }
            // Republish identical raw bytes after a crash or sender removal, never rotate a live challenge.
            try raw.write(to:directory.appendingPathComponent("receiver.json"),options:[.atomic,.completeFileProtection])
            return
        }
        let key = P256.KeyAgreement.PrivateKey()
        var nonce = Data(count:32)
        let status = nonce.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault,32,$0.baseAddress!) }
        guard status == errSecSuccess else { throw failure }
        let raw = try encode(["schema":1,"purpose":"mirsa-setup-transfer","bundle":"com.alaa.mirsa.setup","team":team,"prefix":prefix,"nonce":nonce.base64EncodedString(),"created_at":now,"expires_at":now + 600,"recipient_key":key.publicKey.x963Representation.base64EncodedString()])
        try save(stateKey,encode(["raw":raw.base64EncodedString(),"key":key.rawRepresentation.base64EncodedString()]))
        try? FileManager.default.removeItem(at:directory.appendingPathComponent("envelope.json"))
        try raw.write(to:directory.appendingPathComponent("receiver.json"),options:[.atomic,.completeFileProtection])
    }
    static func beginInstall() throws -> String {
        lock.lock(); defer { lock.unlock() }
        guard !installing, let s = canonicalPayload, let payload = try? json(Data(s.utf8)),
              let b64 = payload["pairing_plist"] as? String, let pairing = Data(base64Encoded:b64) else { throw failure }
        try protectedDirectory(runtime)
        do {
            try pairing.write(to:URL(fileURLWithPath:pairingPath),options:[.atomic,.completeFileProtection])
            try FileManager.default.setAttributes([.posixPermissions:0o600,.protectionKey:FileProtectionType.complete],ofItemAtPath:pairingPath)
            var file = URL(fileURLWithPath:pairingPath); var v = URLResourceValues(); v.isExcludedFromBackup = true; try file.setResourceValues(v)
        } catch { cleanupRuntimeLocked(); throw error }
        installing = true
        return pairingPath
    }
    private static func cleanupRuntimeLocked() { try? FileManager.default.removeItem(atPath:pairingPath) }
    static func endInstall() { lock.lock(); defer { lock.unlock() }; cleanupRuntimeLocked(); installing = false }
}
