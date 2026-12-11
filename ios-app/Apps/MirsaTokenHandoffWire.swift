import Foundation
import CryptoKit
import CoreFoundation
import Security

/// V3 only. No legacy email handoff, arbitrary Keychain import, or password path.
enum MirsaTokenHandoffWire {
    static let domain = "MirsaTokenHandoff/v3"
    static let ttl: UInt64 = 600
    static let requestLimit = 4096
    static let inboxLimit = 524288
    static let payloadLimit = 262144
    enum Failure: Error { case invalid, expired, identity, unavailable, storage, inactive, changed }

    struct Identity: Codable, Equatable {
        let bundleID: String
        let teamID: String
        let applicationIdentifier: String
        let keychainGroup: String

        func check(_ object: [String: Any]) throws {
            guard try string(object, "bundle_id", max: 255) == bundleID,
                  try string(object, "team_id", max: 32) == teamID,
                  try string(object, "application_identifier", max: 512) == applicationIdentifier,
                  try string(object, "keychain_group", max: 512) == keychainGroup else { throw Failure.identity }
        }
    }

    struct Request: Codable, Equatable {
        let json: Data
        var object: [String: Any] { get throws { try canonicalObject(json, limit: requestLimit) } }
        func field(_ name: String) throws -> String { try string(object, name, max: 1024) }
        func validate(identity: Identity, now: UInt64) throws {
            let o = try object
            try exact(o, ["v", "request_id", "bootstrap_id", "created_at", "expires_at", "bundle_id", "team_id", "application_identifier", "keychain_group", "device_id_sha256", "recipient_public_key"])
            guard try integer(o, "v") == 3 else { throw Failure.invalid }
            _ = try hex(o, "request_id"); _ = try hex(o, "bootstrap_id"); _ = try hex(o, "device_id_sha256")
            _ = try base64(o, "recipient_public_key", count: 32)
            try identity.check(o); try validTime(o, now: now)
        }
    }

    struct Opened {
        let plaintext: Data
        let fingerprint: String
        let requestID: String
        let expiresAt: UInt64
    }

    static func canonicalData(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    static func canonicalObject(_ data: Data, limit: Int) throws -> [String: Any] {
        guard !data.isEmpty, data.count <= limit, data.allSatisfy({ $0 < 128 }),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              try canonicalData(object) == data else { throw Failure.invalid }
        return object
    }
    static func exact(_ object: [String: Any], _ keys: Set<String>) throws {
        guard Set(object.keys) == keys else { throw Failure.invalid }
    }
    static func string(_ object: [String: Any], _ key: String, max: Int) throws -> String {
        guard let value = object[key] as? String, !value.isEmpty, value.utf8.count <= max,
              value.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7e }) else { throw Failure.invalid }
        return value
    }
    static func integer(_ object: [String: Any], _ key: String) throws -> UInt64 {
        guard let n = object[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              !String(cString: n.objCType).contains("f"), !String(cString: n.objCType).contains("d"),
              let value = UInt64(n.stringValue) else { throw Failure.invalid }
        return value
    }
    static func hex(_ object: [String: Any], _ key: String) throws -> String {
        let s = try string(object, key, max: 64)
        guard s.count == 64, s.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw Failure.invalid }
        return s
    }
    static func base64(_ object: [String: Any], _ key: String, count: Int? = nil) throws -> Data {
        let s = try string(object, key, max: inboxLimit)
        guard let d = Data(base64Encoded: s), d.base64EncodedString() == s,
              count.map({ d.count == $0 }) ?? (!d.isEmpty && d.count <= payloadLimit) else { throw Failure.invalid }
        return d
    }
    static func validTime(_ o: [String: Any], now: UInt64) throws {
        let created = try integer(o, "created_at"), expires = try integer(o, "expires_at")
        guard expires > created, expires - created <= ttl, created <= now + 30, now < expires else { throw Failure.expired }
    }
    static func request(bootstrap: Data, identity: Identity, now: UInt64,
                        privateKey: Curve25519.KeyAgreement.PrivateKey = .init()) throws -> (Request, Data) {
        let b = try canonicalObject(bootstrap, limit: requestLimit)
        try exact(b, ["v", "bootstrap_id", "created_at", "expires_at", "bundle_id", "team_id", "application_identifier", "keychain_group", "device_id_sha256"])
        guard try integer(b, "v") == 3 else { throw Failure.invalid }
        try identity.check(b); try validTime(b, now: now)
        let bootID = try hex(b, "bootstrap_id"), device = try hex(b, "device_id_sha256")
        var random = Data(count: 32)
        let status = random.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw Failure.unavailable }
        let o: [String: Any] = ["v": 3, "request_id": random.map { String(format: "%02x", $0) }.joined(),
            "bootstrap_id": bootID, "created_at": now, "expires_at": min(now + ttl, try integer(b, "expires_at")),
            "bundle_id": identity.bundleID, "team_id": identity.teamID,
            "application_identifier": identity.applicationIdentifier, "keychain_group": identity.keychainGroup,
            "device_id_sha256": device, "recipient_public_key": privateKey.publicKey.rawRepresentation.base64EncodedString()]
        let r = Request(json: try canonicalData(o)); try r.validate(identity: identity, now: now)
        return (r, privateKey.rawRepresentation)
    }
    static func aad(_ request: Request, senderPublicKey: String) throws -> Data {
        let fields = ["request_id", "bootstrap_id", "created_at", "expires_at", "bundle_id", "team_id", "application_identifier", "keychain_group", "device_id_sha256", "recipient_public_key"]
        let o = try request.object
        var lines = [domain]
        for field in fields {
            if field == "created_at" || field == "expires_at" { lines.append(String(try integer(o, field))) }
            else { lines.append(try string(o, field, max: 1024)) }
        }
        lines.append(senderPublicKey)
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }
    static func transcript(aad: Data, nonce: Data, ciphertext: Data, tag: Data) -> String {
        var bytes = Data((domain + "/approval\0").utf8)
        for d in [aad, nonce, ciphertext, tag] {
            var length = UInt64(d.count).bigEndian
            withUnsafeBytes(of: &length) { bytes.append(contentsOf: $0) }; bytes.append(d)
        }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    static func open(inbox: Data, request: Request, recipientKey: Data, identity: Identity, now: UInt64) throws -> Opened {
        try request.validate(identity: identity, now: now)
        let o = try canonicalObject(inbox, limit: inboxLimit)
        try exact(o, ["v", "request_id", "sender_public_key", "nonce", "ciphertext", "tag"])
        let requestID = try request.field("request_id")
        guard try integer(o, "v") == 3, try hex(o, "request_id") == requestID else { throw Failure.invalid }
        let sender = try base64(o, "sender_public_key", count: 32)
        let nonce = try base64(o, "nonce", count: 12), ciphertext = try base64(o, "ciphertext"), tag = try base64(o, "tag", count: 16)
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: recipientKey)
        guard privateKey.publicKey.rawRepresentation.base64EncodedString() == (try request.field("recipient_public_key")) else { throw Failure.identity }
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: sender))
        guard shared.withUnsafeBytes({ $0.contains(where: { $0 != 0 }) }) else { throw Failure.invalid }
        let authenticated = try aad(request, senderPublicKey: sender.base64EncodedString())
        let id = try request.field("request_id")
        let salt = Data(stride(from: 0, to: id.count, by: 2).map { offset -> UInt8 in
            let start = id.index(id.startIndex, offsetBy: offset)
            return UInt8(id[start..<id.index(start, offsetBy: 2)], radix: 16)!
        })
        var info = Data((domain + "/key\0").utf8); info.append(contentsOf: SHA256.hash(data: authenticated))
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: info, outputByteCount: 32)
        let box = try AES.GCM.SealedBox(nonce: .init(data: nonce), ciphertext: ciphertext, tag: tag)
        let plaintext = try AES.GCM.open(box, using: key, authenticating: authenticated)
        guard !plaintext.isEmpty, plaintext.count <= payloadLimit else { throw Failure.invalid }
        return Opened(plaintext: plaintext, fingerprint: transcript(aad: authenticated, nonce: nonce, ciphertext: ciphertext, tag: tag),
                      requestID: requestID, expiresAt: try integer(request.object, "expires_at"))
    }
}
