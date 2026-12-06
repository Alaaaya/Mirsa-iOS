import Foundation
import Security
import CryptoKit

/// Per-artifact authorization, not physical-device identity. Owner credentials never enter the artifact.
enum RuntimeTranslationBootstrap {
    static var pendingNotice: String {
        switch AppLanguageStore.snapshot {
        case .arabic: return "كمّل التوقيع، والنصوص محفوظة بمرسى. افتح مرسى بعد رجوع خدمة الترجمة، وبعدين أعد فتح التطبيق لحتى ينزل التعريب بلا إعادة توقيع."
        case .english: return "Signing continued and the texts are saved in Mirsa. Open Mirsa after translation recovers, then reopen the signed app to receive Arabic without signing again."
        case .german: return "Die Signierung wurde fortgesetzt und die Texte in Mirsa gespeichert. Nach Wiederherstellung der Übersetzung zuerst Mirsa und dann die signierte App erneut öffnen. Keine erneute Signierung nötig."
        case .kurmanji: return "Îmzekirin berdewam kir û nivîs di Mirsa de hatin tomarkirin. Piştî vegera xizmeta wergerê Mirsa veke, paşê sepanê dîsa veke. Ne hewce ye dîsa îmze bikî."
        case .sorani: return "واژۆکردن بەردەوام بوو و دەقەکان لە مرسى پاشەکەوت کران. دوای گەڕانەوەی خزمەتی وەرگێڕان مرسى بکەرەوە، پاشان ئەپە واژۆکراوەکە دووبارە بکەرەوە بۆ وەرگرتنی وەرگێڕان بەبێ واژۆکردنەوە."
        }
    }
    struct Intent: Codable {
        let version: Int
        let intentId: String
        let bundleId: String
        let revision: String
        let installationId: String
        let endpoint: String
        let publicKey: String
        let keyThumbprint: String
        let account: UUID
        let createdAt: Date
        var items: [RuntimeTranslationRetry.Item]
        var completedSources: Set<String> = []
        var request: [String: Any] {
            ["version": version, "consent": true, "intentId": intentId, "bundleId": bundleId,
             "revision": revision, "installationId": installationId]
        }
        var tag: Data { Data(("app.mirsa.translation.bootstrap.v1." + intentId).utf8) }
    }
    private static let lock = NSLock()
    private static var running = false
    private static func root() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("TranslationBootstrapOutbox", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    private static func path(_ job: Intent) throws -> URL { try root().appendingPathComponent(job.intentId + ".json") }
    private static func save(_ job: Intent) throws {
        try JSONEncoder().encode(job).write(to: path(job), options: [.atomic, .completeFileProtection])
    }
    private static func key(_ intent: Intent) throws -> SecKey {
        let q: [String: Any] = [kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: intent.tag,
                               kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecReturnRef as String: true]
        var ref: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &ref) == errSecSuccess, let ref else { throw RuntimeTranslationError.invalid }
        return (ref as! SecKey)
    }
    // Security exports RSA public keys as PKCS#1. Wrap it in standard DER SubjectPublicKeyInfo.
    static func spki(_ pkcs1: Data) -> Data {
        func tlv(_ tag: UInt8, _ bytes: Data) -> Data {
            let n = bytes.count
            let length: [UInt8] = n < 128 ? [UInt8(n)] : n < 256 ? [0x81, UInt8(n)] : [0x82, UInt8(n >> 8), UInt8(n & 255)]
            return Data([tag] + length) + bytes
        }
        let rsaOID = Data([0x30,0x0d,0x06,0x09,0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x01,0x05,0x00])
        return tlv(0x30, rsaOID + tlv(0x03, Data([0]) + pkcs1))
    }
    static func create(bundle: String, revision: String, items: [ArabicIPALocalizer.Item], endpoint: URL) throws -> Intent {
        guard let session = KeychainSessionStore().load(), let account = try? ForgeClient.fixUserID(session.accessToken),
              IPAEditorService.validBundleID(bundle), revision.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              endpoint.scheme == "https", DiscoveryURLPolicy.isSafe(endpoint), endpoint.query == nil, endpoint.fragment == nil,
              endpoint.user == nil, endpoint.password == nil else { throw RuntimeTranslationError.invalid }
        let id = UUID().uuidString.lowercased()
        let tag = Data(("app.mirsa.translation.bootstrap.v1." + id).utf8)
        let attrs: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [kSecAttrIsPermanent as String: true, kSecAttrApplicationTag as String: tag,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]]
        guard let privateKey = SecKeyCreateRandomKey(attrs as CFDictionary, nil),
              let publicKey = SecKeyCopyPublicKey(privateKey),
              let external = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else { throw RuntimeTranslationError.invalid }
        let der = spki(external)
        let job = Intent(version: 1, intentId: id, bundleId: bundle, revision: revision,
                         installationId: UUID().uuidString.lowercased(), endpoint: endpoint.absoluteString,
                         publicKey: der.base64EncodedString(), keyThumbprint: SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined(),
                         account: account, createdAt: Date(), items: items.map { .init(id: $0.id, text: $0.text) })
        do { try save(job) } catch { SecItemDelete([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: tag] as CFDictionary); throw error }
        return job
    }
    static func configuration(_ job: Intent) throws -> [String: Any] {
        guard let privateKey = SecKeyCopyExternalRepresentation(try key(job), nil) as Data? else { throw RuntimeTranslationError.invalid }
        // Never serialize account, public text outbox, account session, or a server signing key.
        return ["version": 1, "intentId": job.intentId, "bundleId": job.bundleId, "revision": job.revision,
                "installationId": job.installationId, "endpoint": job.endpoint, "keyThumbprint": job.keyThumbprint,
                "publicKey": job.publicKey, "privateKey": privateKey.base64EncodedString()]
    }
    static func validConfiguration(_ value: [String: Any]?, bundle: String, revision: String) -> Bool {
        guard let value, value["version"] as? Int == 1, value["bundleId"] as? String == bundle,
              value["revision"] as? String == revision, let intent = value["intentId"] as? String, UUID(uuidString: intent) != nil,
              let installation = value["installationId"] as? String, UUID(uuidString: installation) != nil,
              let raw = value["endpoint"] as? String, let url = URL(string: raw), url.scheme == "https", DiscoveryURLPolicy.isSafe(url),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let pub = value["publicKey"] as? String, let der = Data(base64Encoded: pub), der.count < 1024,
              let privateValue = value["privateKey"] as? String, let privateData = Data(base64Encoded: privateValue), privateData.count < 2048,
              value["keyThumbprint"] as? String == SHA256.hash(data: der).map({ String(format: "%02x", $0) }).joined(),
              let key = SecKeyCreateWithData(privateData as CFData, [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeyClass as String: kSecAttrKeyClassPrivate, kSecAttrKeySizeInBits as String: 2048] as CFDictionary, nil),
              let publicKey = SecKeyCopyPublicKey(key), let external = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              spki(external) == der else { return false }
        return true
    }
    private static func begin() -> Bool { lock.lock(); defer { lock.unlock() }; guard !running else { return false }; running = true; return true }
    private static func finish() { lock.lock(); running = false; lock.unlock() }
    static func resume() async {
        guard begin() else { return }; defer { finish() }
        do {
            let auth = DiscoveryAuthClient(projectURL: URL(string: WebBackendConfig.defaultProject)!, publishableKey: WebBackendConfig.defaultPublishableKey, store: KeychainSessionStore(), http: SafeMetadataHTTP(), existingOnly: true)
            let token = try await auth.token(forceRefresh: false)
            let account = try ForgeClient.fixUserID(token)
            let http = RuntimeTranslationHTTP()
            for file in try FileManager.default.contentsOfDirectory(at: root(), includingPropertiesForKeys: nil) where file.pathExtension == "json" {
                do {
                    var job = try JSONDecoder().decode(Intent.self, from: Data(contentsOf: file))
                    guard job.account == account, let endpoint = URL(string: job.endpoint), endpoint == RuntimeArabicBackendTranslator.defaultEndpoint() else { continue }
                    var register = job.request; register["action"] = "bootstrap_register"; register["publicKey"] = job.publicKey
                    let registered = try await http.post(endpoint, token: token, object: register)
                    guard let receipt = registered["bootstrap"] as? [String: Any], receipt["version"] as? Int == 1,
                          receipt["intentId"] as? String == job.intentId, receipt["keyThumbprint"] as? String == job.keyThumbprint,
                          receipt["state"] as? String == "registered" else { continue }
                    // Registration authorizes only this build. Full scanned text remains until queue receipts cover every source.
                    let issued = try await http.post(endpoint, token: token, object: ["action": "issue", "consent": true,
                        "bundleId": job.bundleId, "revision": job.revision, "installationId": job.installationId])
                    guard let online = RuntimeArabicBackendTranslator.validOnline(issued["online"] as? [String: String], bundleID: job.bundleId, revision: job.revision),
                          let activation = online["activation"], RuntimeArabicBackendTranslator().activationScope(activation, account: account,
                            bundle: job.bundleId, revision: job.revision, installation: job.installationId, capability: online["token"] ?? "") else { continue }
                    let pending = job.items.filter { !job.completedSources.contains($0.text) }.map { ArabicIPALocalizer.Item(id: $0.id, text: $0.text) }
                    for group in RuntimeArabicBackendTranslator.fastAttemptGroups(pending) {
                        try Task.checkCancellation()
                        let reply = try await http.post(endpoint, token: token, activation: activation, object: ["action": "dictionary", "consent": true,
                            "bundleId": job.bundleId, "revision": job.revision, "items": group.map { ["id": $0.id, "text": $0.text] }])
                        guard reply["bundleId"] as? String == job.bundleId, reply["revision"] as? String == job.revision,
                              RuntimeArabicBackendTranslator.queueReceipt(reply, sources: group.map(\.text)) != nil else { throw RuntimeTranslationError.invalid }
                        job.completedSources.formUnion(group.map(\.text)); try save(job)
                    }
                    guard Set(job.items.map(\.text)).isSubset(of: job.completedSources) else { continue }
                    try FileManager.default.removeItem(at: file)
                    // The signed artifact already holds its unique proof. Remove the app-local private key after acknowledged submission.
                    SecItemDelete([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: job.tag] as CFDictionary)
                } catch { continue } // Never drop a job or block the next account-owned job on an HTTP error.
            }
        } catch { /* Existing account authentication will retry on the next foreground. */ }
    }
}
