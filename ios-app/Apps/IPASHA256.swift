import Foundation
import CryptoKit

/// Streaming SHA-256 for large files. IPAs can be several hundred MB, so the
/// file is read in bounded chunks and never loaded into memory at once.
enum IPASHA256 {
    /// 256 KiB per read: small enough to stay memory-flat, big enough to keep
    /// the hasher busy on multi-hundred-MB IPAs.
    static let defaultChunkSize = 256 * 1024

    struct Digest: Equatable, Sendable {
        /// Lowercase hexadecimal SHA-256 (64 characters).
        let hex: String
        /// Number of bytes hashed.
        let fileSize: Int64
    }

    enum ExpectedHashResult: Equatable, Sendable {
        case verified
        case mismatch
        case invalidExpectedHash
        case computedOnly
    }

    /// Streams the file at `url` through SHA-256 in chunks and returns the
    /// lowercase hex digest plus the byte size actually hashed.
    static func hash(fileAt url: URL,
                     chunkSize: Int = IPASHA256.defaultChunkSize,
                     progress: ((Int64) -> Void)? = nil,
                     isCancelled: (() -> Bool)? = nil) throws -> Digest {
        guard chunkSize > 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while true {
            if isCancelled?() == true { throw CancellationError() }
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            total += Int64(chunk.count)
            progress?(total)
        }
        return Digest(hex: hexString(hasher.finalize()), fileSize: total)
    }

    /// Hashes in-memory data in bounded slices (used for small inputs and tests).
    static func hash(data: Data, chunkSize: Int = IPASHA256.defaultChunkSize) -> String {
        let size = max(1, chunkSize)
        var hasher = SHA256()
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = data.index(offset, offsetBy: size, limitedBy: data.endIndex) ?? data.endIndex
            hasher.update(data: data[offset..<end])
            offset = end
        }
        return hexString(hasher.finalize())
    }

    private static func hexString(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Normalizes a pasted expected hash: lowercased with all whitespace and
    /// colons removed. Returns nil unless exactly 64 hexadecimal characters.
    static func normalizeExpected(_ raw: String) -> String? {
        let hex = "0123456789abcdef"
        let cleaned = String(raw.lowercased().filter { !$0.isWhitespace && $0 != ":" })
        guard cleaned.count == 64, cleaned.allSatisfy({ hex.contains($0) }) else { return nil }
        return cleaned
    }

    /// Compares a computed digest with an optional pasted expected hash.
    /// Empty/whitespace-only input means no expectation was entered.
    static func verify(computed: String, expected: String?) -> ExpectedHashResult {
        let trimmed = (expected ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .computedOnly }
        guard let normalized = normalizeExpected(trimmed) else { return .invalidExpectedHash }
        return normalized == computed.lowercased() ? .verified : .mismatch
    }
}
