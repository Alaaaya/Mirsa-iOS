import Foundation
import CryptoKit
import Security

/// Local-only envelope primitive. Deliberately has no endpoint, upload or fake recovery screen.
/// A reviewed authenticated, bounded service and explicit consent flow are required before deployment.
enum PortableBackup43Recovery {
    static let maxPlaintext = 16 * 1024 * 1024
    struct Envelope: Codable {
        let version: Int
        let salt: Data
        let sealed: Data
    }
    struct Created { let envelope: Data; let recoveryCode: String }
    enum Failure: Error { case random, invalid }
    static func random(_ length: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: length)
        guard SecRandomCopyBytes(kSecRandomDefault, length, &bytes) == errSecSuccess else { throw Failure.random }
        return Data(bytes)
    }
    static func recoveryKey(_ code: String) throws -> Data {
        guard code.utf8.count <= 80 else { throw Failure.invalid }
        let text = code.replacingOccurrences(of: "-", with: "").lowercased()
        guard text.utf8.count == 64 else { throw Failure.invalid }
        let characters = Array(text.utf8)
        func nibble(_ c: UInt8) throws -> UInt8 {
            if (48...57).contains(c) { return c - 48 }
            if (97...102).contains(c) { return c - 97 + 10 }
            throw Failure.invalid
        }
        var key = Data()
        for index in stride(from: 0, to: 64, by: 2) { try key.append((nibble(characters[index]) << 4) | nibble(characters[index + 1])) }
        return key
    }
    static func context(_ salt: Data) -> Data { Data("Mirsa private recovery envelope v1\n".utf8) + salt }
    static func key(_ secret: Data, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: salt,
                               info: Data("Mirsa recovery key v1".utf8), outputByteCount: 32)
    }
    static func seal(_ plaintext: Data) throws -> Created {
        guard !plaintext.isEmpty, plaintext.count <= maxPlaintext else { throw Failure.invalid }
        let secret = try random(32), salt = try random(16)
        let box = try AES.GCM.seal(plaintext, using: key(secret, salt: salt), authenticating: context(salt))
        guard let combined = box.combined else { throw Failure.invalid }
        let code = secret.map { String(format: "%02x", $0) }.joined()
        let grouped = stride(from: 0, to: 64, by: 8).map { offset -> String in
            let start = code.index(code.startIndex, offsetBy: offset)
            return String(code[start..<code.index(start, offsetBy: 8)])
        }.joined(separator: "-")
        return Created(envelope: try JSONEncoder().encode(Envelope(version: 1, salt: salt, sealed: combined)), recoveryCode: grouped)
    }
    static func open(_ data: Data, recoveryCode: String) throws -> Data {
        guard data.count <= (maxPlaintext + 28) * 2 + 1024 else { throw Failure.invalid }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.version == 1, envelope.salt.count == 16, envelope.sealed.count >= 29,
              envelope.sealed.count <= maxPlaintext + 28 else { throw Failure.invalid }
        let secret = try recoveryKey(recoveryCode)
        let result = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.sealed), using: key(secret, salt: envelope.salt), authenticating: context(envelope.salt))
        guard !result.isEmpty, result.count <= maxPlaintext else { throw Failure.invalid }
        return result
    }
}
