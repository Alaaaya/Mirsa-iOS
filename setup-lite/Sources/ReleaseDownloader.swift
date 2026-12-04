import Foundation
import CryptoKit

/// Downloads the exact Mirsa.ipa asset from the latest public GitHub release.
enum ReleaseDownloader {
    static let api = URL(string: "https://api.github.com/repos/Alaaaya/Mirsa-iOS/releases/latest")!
    static let maxBytes: Int64 = 2 * 1024 * 1024 * 1024
    static let allowedHosts = ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]

    static func fetchLatest(progress: @escaping (Double, String) -> Void) async throws -> String {
        var req = URLRequest(url: api)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        try check(resp)
        guard let rel = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = rel["assets"] as? [[String: Any]],
              let a = assets.first(where: { ($0["name"] as? String) == "Mirsa.ipa" }),
              let s = a["browser_download_url"] as? String, let url = URL(string: s),
              url.scheme == "https", let h = url.host, allowedHosts.contains(h) else {
            throw SetupError.msg("ما لقينا Mirsa.ipa في آخر إصدار")
        }
        guard let d = a["digest"] as? String, d.hasPrefix("sha256:") else {
            throw SetupError.msg("الإصدار ما فيه بصمة تحقق")
        }
        let digest = String(d.dropFirst(7)).lowercased()
        guard digest.count == 64, digest.allSatisfy({ $0.isHexDigit && $0.isASCII }) else {
            throw SetupError.msg("بصمة الإصدار غير صالحة")
        }
        let size = (a["size"] as? Int64) ?? Int64((a["size"] as? Int) ?? 0)
        if size <= 0 || size > maxBytes { throw SetupError.msg("الملف كبير") }

        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("Mirsa-\(UUID().uuidString).ipa")
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        var verified = false
        defer { if !verified { try? FileManager.default.removeItem(at: dest) } }
        let fh = try FileHandle(forWritingTo: dest)
        defer { try? fh.close() }
        var r = URLRequest(url: url); r.timeoutInterval = 60
        let (bytes, resp2) = try await URLSession.shared.bytes(for: r)
        try check(resp2)
        if let fin = resp2.url, fin.scheme != "https" || !(fin.host.map { h in allowedHosts.contains(h) || h.hasSuffix(".githubusercontent.com") } ?? false) {
            throw SetupError.msg("عنوان تنزيل غير مسموح")
        }
        let total = resp2.expectedContentLength > 0 ? resp2.expectedContentLength : size
        var hasher = SHA256(), buf = Data(), got: Int64 = 0
        do {
            for try await b in bytes {
                try Task.checkCancellation()
                buf.append(b); got += 1
                if got > maxBytes { throw SetupError.msg("الملف أكبر من المسموح") }
                if buf.count >= 1 << 18 {
                    hasher.update(data: buf); try fh.write(contentsOf: buf); buf.removeAll(keepingCapacity: true)
                    if total > 0 { progress(min(1, Double(got) / Double(total)), "تنزيل مرسى") }
                }
            }
            hasher.update(data: buf); try fh.write(contentsOf: buf)
            guard got == size else { throw SetupError.msg("حجم التنزيل غير مطابق") }
            let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard hex == digest else { throw SetupError.msg("بصمة الملف غير مطابقة") }
        } catch { try? FileManager.default.removeItem(at: dest); throw error }
        verified = true
        progress(1, "تم التنزيل")
        return dest.path
    }

    private static func check(_ r: URLResponse) throws {
        guard let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode) else {
            throw SetupError.msg("خطأ بالشبكة (\((r as? HTTPURLResponse)?.statusCode ?? 0))")
        }
    }
}
