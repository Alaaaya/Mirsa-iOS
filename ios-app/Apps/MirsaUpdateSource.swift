import Foundation
import CryptoKit

/// Owner-controlled update manifest for Mirsa's in-app updater (2.9.8, build 8.544.46).
///
/// The GitHub "latest release" still publishes an old IPA (8.544.2) and the hosted
/// Mirsa-45.ipa is not safe over 8.544.44, so the updater reads a small manifest whose
/// URL is set at build time (`MirsaUpdateManifestURL` in Info.plist, from the
/// `MIRSA_UPDATE_MANIFEST_URL` build setting). Until the owner fills that setting the
/// updater falls back to GitHub, where the downgrade guard refuses older builds.
///
/// Manifest (canonical example: docs/update-manifest-298.example.json):
/// {"schema":1,"bundle_id":"com.alaa.mirsa","version":"2.9.8","build":"8.544.46",
///  "ipa_url":"https://…/Mirsa-46.ipa","sha256":"<64 lowercase hex>",
///  "notes":{"ar":"…","en":"…"}}
struct MirsaUpdateManifest: Decodable, Equatable {
    let schema: Int
    let bundle_id: String?
    let version: String
    let build: String
    let ipa_url: URL
    let sha256: String
    let notes: [String: String]?
}

enum MirsaUpdateSource {
    static let infoKey = "MirsaUpdateManifestURL"
    static let bundleID = "com.alaa.mirsa"

    /// nil when unset, not HTTPS, or still the documented placeholder.
    static func manifestURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              !raw.contains("REPLACE"), !raw.contains("$("),
              let url = URL(string: raw), url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
    static var configuredURL: URL? {
        manifestURL(Bundle.main.object(forInfoDictionaryKey: infoKey) as? String)
    }

    /// Strict shape check. A manifest that names another app, a non-HTTPS IPA,
    /// an unparsable build or a malformed digest is ignored, never "fixed".
    static func validate(_ m: MirsaUpdateManifest) -> Bool {
        m.schema == 1 && (m.bundle_id == nil || m.bundle_id == bundleID)
            && UpdaterMetadata.components(m.build) != nil
            && UpdaterMetadata.components(m.version) != nil
            && m.ipa_url.scheme == "https" && m.ipa_url.host?.isEmpty == false
            && m.ipa_url.user == nil && m.ipa_url.password == nil
            && m.sha256.count == 64 && m.sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func decode(_ data: Data) -> MirsaUpdateManifest? {
        guard data.count <= 64 * 1024, let m = try? JSONDecoder().decode(MirsaUpdateManifest.self, from: data),
              validate(m) else { return nil }
        return m
    }

    /// Fetch the configured manifest. nil = not configured or unusable.
    static func fetch() async -> MirsaUpdateManifest? {
        guard let url = configuredURL else { return nil }
        return await fetch(from: url) { try await URLSession.shared.data(for: $0) }
    }

    /// The injected transport keeps fail-closed behavior testable without network or cache.
    static func fetch(from url: URL,
                      load: (URLRequest) async throws -> (Data, URLResponse)) async -> MirsaUpdateManifest? {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        req.setValue("Mirsa", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await load(req),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return decode(data)
    }

    /// Expected IPA digest per manifest URL, recorded when the manifest was read.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var digests: [URL: String] = [:]
    static func expect(_ digest: String, for url: URL) { lock.lock(); digests[url] = digest; lock.unlock() }
    static func expectedDigest(for url: URL) -> String? { lock.lock(); defer { lock.unlock() }; return digests[url] }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Downloaded bytes must equal the manifest digest when one is recorded.
    static func verifyDigest(_ file: URL, source: URL) throws {
        guard let expected = expectedDigest(for: source) else { return }
        guard try sha256(of: file) == expected else {
            throw NSError(domain: "Mirsa", code: 3, userInfo: [NSLocalizedDescriptionKey:
                tr("The update file does not match its published checksum. Nothing was installed.",
                   "ملف التحديث ما بيطابق البصمة المنشورة. ما تثبّت شي.")])
        }
    }
}
