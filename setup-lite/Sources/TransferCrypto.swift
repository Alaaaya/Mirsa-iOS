import Foundation
import CryptoKit
import CoreFoundation

/// Pure CryptoKit boundary, also compiled by the macOS synthetic interop harness.
enum TransferCrypto {
    enum Failure: Error { case invalid }
    static let info = Data("MIRSA_SETUP_TRANSFER_V1".utf8)
    static func object(_ data: Data, keys: Set<String>, limit: Int) throws -> [String: Any] {
        guard !data.isEmpty, data.count <= limit, try uniqueFlatKeys(data),
              let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(o.keys) == keys, let schema = o["schema"] as? NSNumber,
              CFGetTypeID(schema) != CFBooleanGetTypeID(), schema.intValue == 1,
              schema.doubleValue == 1 else { throw Failure.invalid }
        return o
    }
    /// Protocol objects are flat. Scan string boundaries before JSONSerialization loses duplicate keys.
    private static func uniqueFlatKeys(_ data: Data) throws -> Bool {
        let b = Array(data); var i = 0; var keys = Set<String>()
        func whitespace() { while i < b.count && [UInt8(32),9,10,13].contains(b[i]) { i += 1 } }
        func stringEnd() throws -> Int {
            guard i < b.count, b[i] == 34 else { throw Failure.invalid }
            let start = i; i += 1
            while i < b.count {
                if b[i] == 92 { i += 2; continue }
                if b[i] == 34 { i += 1; return start }
                i += 1
            }
            throw Failure.invalid
        }
        whitespace(); guard i < b.count, b[i] == 123 else { return false }; i += 1
        while true {
            whitespace()
            if i < b.count, b[i] == 125 { i += 1; whitespace(); return i == b.count }
            let start = try stringEnd()
            guard let key = try JSONSerialization.jsonObject(with:Data(b[start..<i]),options:[.fragmentsAllowed]) as? String,
                  keys.insert(key).inserted else { return false }
            whitespace(); guard i < b.count, b[i] == 58 else { return false }; i += 1; whitespace()
            guard i < b.count else { return false }
            if b[i] == 34 { _ = try stringEnd() }
            else {
                let start = i
                while i < b.count && b[i] != 44 && b[i] != 125 {
                    if b[i] == 123 || b[i] == 91 { return false }; i += 1
                }
                guard i > start else { return false }
            }
            whitespace(); guard i < b.count else { return false }
            if b[i] == 44 { i += 1; continue }
            guard b[i] == 125 else { return false }
        }
    }
    /// Caller serializes with challenge generation/install. A throwing write never retires the challenge.
    static func commit(payload: String, nonce: String, previous: Data?, write: (Data) throws -> Void) throws {
        if let previous, let o = try JSONSerialization.jsonObject(with: previous) as? [String: Any],
           o["consumed_nonce"] as? String == nonce { throw Failure.invalid }
        let blob = try JSONSerialization.data(withJSONObject: ["schema":1,"consumed_nonce":nonce,"payload":payload], options:[.sortedKeys])
        try write(blob)
    }
    static func bytes(_ o: [String: Any], _ key: String, max: Int) throws -> Data {
        guard let s = o[key] as? String, let d = Data(base64Encoded: s), d.count <= max,
              d.base64EncodedString() == s else { throw Failure.invalid }; return d
    }
    static func challenge(_ raw: Data, team: String, prefix: String, now: Int64) throws -> [String: Any] {
        let c = try object(raw, keys: ["schema","purpose","bundle","team","prefix","nonce","created_at","expires_at","recipient_key"], limit: 8192)
        guard c["purpose"] as? String == "mirsa-setup-transfer", c["bundle"] as? String == "com.alaa.mirsa.setup",
              c["team"] as? String == team, c["prefix"] as? String == prefix,
              team.count == 10, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }),
              let start = c["created_at"] as? NSNumber, let end = c["expires_at"] as? NSNumber,
              CFGetTypeID(start) != CFBooleanGetTypeID(), CFGetTypeID(end) != CFBooleanGetTypeID(),
              start.doubleValue == Double(start.int64Value), end.doubleValue == Double(end.int64Value),
              start.int64Value <= now, end.int64Value > now,
              end.int64Value > start.int64Value,
              !end.int64Value.subtractingReportingOverflow(start.int64Value).overflow,
              end.int64Value.subtractingReportingOverflow(start.int64Value).partialValue <= 600,
              try bytes(c,"nonce",max:32).count == 32,
              try bytes(c,"recipient_key",max:65).count == 65 else { throw Failure.invalid }
        return c
    }
    static func open(envelope: Data, raw: Data, privateKey: Data, team: String, prefix: String, now: Int64) throws -> Data {
        let challenge = try challenge(raw, team: team, prefix: prefix, now: now)
        let e = try object(envelope, keys: ["schema","context","encapsulated_key","ciphertext"], limit: 3 * 1024 * 1024)
        guard try bytes(e,"context",max:8192) == raw else { throw Failure.invalid }
        let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        guard try bytes(challenge,"recipient_key",max:65) == key.publicKey.x963Representation else { throw Failure.invalid }
        let enc = try bytes(e,"encapsulated_key",max:65)
        guard enc.count == 65 else { throw Failure.invalid }
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: .P256_SHA256_AES_GCM_256, info: info, encapsulatedKey: enc)
        let payload = try recipient.open(try bytes(e,"ciphertext",max: 2 * 1024 * 1024), authenticating: raw)
        let p = try object(payload, keys: ["schema","email","team","prefix","bundle","nonce","device_udid","certificate_der","private_key_pkcs8","pairing_plist"], limit: 2 * 1024 * 1024)
        for k in ["team","prefix","bundle","nonce"] { guard p[k] as? String == challenge[k] as? String else { throw Failure.invalid } }
        guard let email = p["email"] as? String, email.utf8.count <= 254, email.contains("@"), !email.isEmpty,
              !email.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let udid = p["device_udid"] as? String, !udid.isEmpty, udid.utf8.count <= 64,
              udid.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) || $0 == 45 }),
              !(try bytes(p,"certificate_der",max:65536)).isEmpty,
              !(try bytes(p,"private_key_pkcs8",max:16384)).isEmpty,
              !(try bytes(p,"pairing_plist",max:1048576)).isEmpty else { throw Failure.invalid }
        return payload
    }
}
