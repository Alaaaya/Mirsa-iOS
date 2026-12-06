import Foundation
import CryptoKit

/// Protected local outbox. Never stores account credentials or claims unacknowledged work is queued remotely.
enum RuntimeTranslationRetry {
    struct Item: Codable { let id: String; let text: String }
    struct Job: Codable { let account: UUID; let bundle: String; let revision: String; var items: [Item] }
    private static let lock = NSLock()
    private static var running = false
    static var notice: String {
        switch AppLanguageStore.snapshot {
        case .arabic: return "كمّل التوقيع بالنصوص الأصلية. تعذّرت خدمة الترجمة مؤقتاً؛ منحاول نبعث النصوص المحفوظة لما تفتح مرسى من جديد. الترجمة بتنزل قريباً بعد رجوع الخدمة؛ إذا ما تفعّل التعريب بهالنسخة، بتحتاج تعيد توقيعها."
        case .english: return "Signing continued with original text. Translation is temporarily unavailable. Saved texts will retry when Mirsa reopens. Translation follows after service recovery; if this copy has no translation activation, sign it again."
        case .german: return "Die Signierung wurde mit Originaltexten fortgesetzt. Gespeicherte Texte werden beim erneuten Öffnen von Mirsa gesendet. Ohne Übersetzungsaktivierung muss diese Kopie erneut signiert werden."
        case .kurmanji: return "Îmzekirin bi nivîsa orîjînal berdewam kir. Nivîsên tomarkirî dema Mirsa dîsa vebe tên şandin. Ger werger nehatibe çalakkirin, vê nusxeyê dîsa îmze bike."
        case .sorani: return "واژۆکردن بە دەقە ڕەسەنەکان بەردەوام بوو. دەقە پاشەکەوتکراوەکان لە کردنەوەی دووبارەی مرسى دەنێردرێن. ئەگەر وەرگێڕان چالاک نەبووبێت، ئەم وەشانە دووبارە واژۆ بکە."
        }
    }
    private static func root() throws -> URL {
        let url = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("TranslationOutbox", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private static func path(_ job: Job) throws -> URL {
        let key = job.account.uuidString + "|" + job.bundle + "|" + job.revision
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return try root().appendingPathComponent(hash + ".json")
    }
    static func persist(account: UUID, bundle: String, revision: String, items: [ArabicIPALocalizer.Item]) throws {
        lock.lock(); defer { lock.unlock() }
        var job = Job(account: account, bundle: bundle, revision: revision, items: items.map { Item(id: $0.id, text: $0.text) })
        let url = try path(job)
        if let data = try? Data(contentsOf: url), let old = try? JSONDecoder().decode(Job.self, from: data) {
            var known = Set(job.items.map(\.text))
            job.items += old.items.filter { known.insert($0.text).inserted }
        }
        try JSONEncoder().encode(job).write(to: url, options: [.atomic, .completeFileProtection])
    }
    private static func acknowledge(_ sent: Job, url: URL) throws {
        lock.lock(); defer { lock.unlock() }
        var current = try JSONDecoder().decode(Job.self, from: Data(contentsOf: url))
        guard current.account == sent.account, current.bundle == sent.bundle, current.revision == sent.revision else { return }
        let acknowledged = Set(sent.items.map(\.text))
        current.items.removeAll { acknowledged.contains($0.text) }
        if current.items.isEmpty { try FileManager.default.removeItem(at: url) }
        else { try JSONEncoder().encode(current).write(to: url, options: [.atomic, .completeFileProtection]) }
    }
    private static func begin() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return false }; running = true; return true
    }
    private static func finish() { lock.lock(); running = false; lock.unlock() }
    static func resume() async {
        guard begin() else { return }; defer { finish() }
        do {
            let auth = DiscoveryAuthClient(projectURL: URL(string: WebBackendConfig.defaultProject)!, publishableKey: WebBackendConfig.defaultPublishableKey, store: KeychainSessionStore(), http: SafeMetadataHTTP(), existingOnly: true)
            let token = try await auth.token(forceRefresh: false)
            let account = try ForgeClient.fixUserID(token)
            guard let endpoint = RuntimeArabicBackendTranslator.defaultEndpoint() else { return }
            for url in try FileManager.default.contentsOfDirectory(at: root(), includingPropertiesForKeys: nil) where url.pathExtension == "json" {
                let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: url))
                guard job.account == account else { continue }
                let items = job.items.map { ArabicIPALocalizer.Item(id: $0.id, text: $0.text) }
                let package = try await RuntimeArabicBackendTranslator().dictionary(bundleID: job.bundle, revision: job.revision, items: items)
                guard let online = package.online, let activation = online["activation"] else { continue }
                for group in RuntimeArabicBackendTranslator.fastAttemptGroups(items) {
                    try Task.checkCancellation()
                    let reply = try await RuntimeTranslationHTTP().post(endpoint, token: token, activation: activation, object: ["action": "dictionary", "consent": true, "bundleId": job.bundle, "revision": job.revision, "items": group.map { ["id": $0.id, "text": $0.text] }])
                    guard reply["bundleId"] as? String == job.bundle, reply["revision"] as? String == job.revision,
                          RuntimeArabicBackendTranslator.queueReceipt(reply, sources: group.map(\.text)) != nil else { return }
                }
                try acknowledge(job, url: url)
            }
        } catch { /* Durable payload remains for the next foreground retry. */ }
    }
}
