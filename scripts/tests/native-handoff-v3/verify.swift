import Foundation
import CryptoKit

// Standalone synthetic CRYPTO-FRAMING fixture only.
// Contract d24b9e899665888b59d1fc0821a1d41fa30be2ba.
// Not a typed CredentialBundle, certificate, Apple trust, storage, or device test.
// Deterministic keys/nonces MUST NEVER be used for a real transfer.
// No input files, network, credentials, app APIs, or shared expected outputs.

enum FixtureFailure: Error {
    case invariant(String)
}
func require(_ condition: Bool, _ label: String) throws {
    if !condition { throw FixtureFailure.invariant(label) }
}
func reject(_ label: String, _ operation: () throws -> Void) throws {
    var rejected = false
    do { try operation() } catch { rejected = true }
    try require(rejected, "mutation accepted " + label)
}
func unhex(_ text: String) throws -> Data {
    let chars = Array(text.utf8)
    try require(chars.count % 2 == 0, "hex length")
    func nibble(_ b: UInt8) throws -> UInt8 {
        if b >= 48 && b <= 57 { return b - 48 }
        if b >= 97 && b <= 102 { return b - 97 + 10 }
        throw FixtureFailure.invariant("noncanonical hex")
    }
    var bytes = [UInt8]()
    for i in stride(from: 0, to: chars.count, by: 2) {
        let hi = try nibble(chars[i])
        let lo = try nibble(chars[i + 1])
        bytes.append((hi << 4) | lo)
    }
    return Data(bytes)
}
func hex(_ data: Data) -> String {
    let alphabet = Array("0123456789abcdef".utf8)
    var result = [UInt8]()
    for byte in data {
        result.append(alphabet[Int(byte >> 4)])
        result.append(alphabet[Int(byte & 15)])
    }
    return String(decoding: result, as: UTF8.self)
}
func sha(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
func utf8(_ text: String) -> Data { Data(text.utf8) }
func aadFor(_ fields: [String]) throws -> Data {
    try require(fields.count == 9, "AAD field count")
    var data = Data()
    for field in fields {
        try require(!field.utf8.contains(0) && !field.utf8.contains(10)
                    && !field.utf8.contains(13), "AAD delimiter injection")
        data.append(contentsOf: field.utf8)
        data.append(10)
    }
    return data
}
func frame(_ data: Data) -> Data {
    let length = UInt64(data.count)
    var result = Data()
    for shift in stride(from: 56, through: 0, by: -8) {
        result.append(UInt8(truncatingIfNeeded: length >> shift))
    }
    result.append(data)
    return result
}
func approval(_ aad: Data, _ nonce: Data, _ ciphertext: Data, _ tag: Data) -> Data {
    var transcript = utf8("MirsaNativeRefresh/v3/approval")
    transcript.append(0)
    for part in [aad, nonce, ciphertext, tag] { transcript.append(frame(part)) }
    return sha(transcript)
}
func flipped(_ data: Data) throws -> Data {
    var bytes = Array(data)
    try require(!bytes.isEmpty, "empty mutation")
    bytes[0] ^= 1
    return Data(bytes)
}
func derive(_ secret: Data, _ salt: Data, _ info: Data) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret),
                          salt: salt, info: info, outputByteCount: 32)
}
func checkedShared(_ privateKey: Curve25519.KeyAgreement.PrivateKey,
                   _ publicRaw: Data) throws -> Data {
    try require(publicRaw.count == 32, "public length")
    let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicRaw)
    let shared = try privateKey.sharedSecretFromKeyAgreement(with: publicKey)
    let bytes = shared.withUnsafeBytes { Data($0) }
    try require(bytes.count == 32 && bytes.contains(where: { $0 != 0 }), "zero shared")
    return bytes
}
// Deliberately ONLY checks three-way request equality in synthetic JSON.
// JSONSerialization here is NOT a duplicate-key/strict typed production parser.
func checkRequestBinding(_ plaintext: Data, pending: String, envelope: String) throws {
    let object = try JSONSerialization.jsonObject(with: plaintext)
    guard let fields = object as? [String: Any],
          let payloadID = fields["request_id"] as? String else {
        throw FixtureFailure.invariant("synthetic request missing")
    }
    try require(payloadID == pending && envelope == pending, "three-way request ID")
}

func run() throws {
    let recipientRaw = try unhex("a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf")
    let senderRaw = try unhex("c0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedf")
    let requestID = "e0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"
    let created: UInt64 = 1800000000
    let expires: UInt64 = 1800000600
    let bundle = "com.example.mirsa.fixture"
    let team = "TESTTEAM01"
    let liveUDID = "TEST-DEVICE-0001"
    let nonceBytes = try unhex("101112131415161718191a1b")
    let plaintext = utf8(#"{"v":3,"request_id":"e0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff","fixture":"synthetic crypto only"}"#)
    let salt = try unhex(requestID)
    try require(expires == created + 600, "request TTL")
    try require(salt.count == 32 && nonceBytes.count == 12, "input lengths")
    try require(plaintext.last == 125, "literal ends at closing brace")

    let recipient = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: recipientRaw)
    let sender = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: senderRaw)
    let recipientPublic = recipient.publicKey.rawRepresentation
    let senderPublic = sender.publicKey.rawRepresentation
    try require(recipientPublic.count == 32 && senderPublic.count == 32, "public sizes")
    let fields = [
        "MirsaNativeRefresh/v3", requestID, String(created), String(expires),
        bundle, team, recipientPublic.base64EncodedString(),
        senderPublic.base64EncodedString(), hex(sha(utf8(liveUDID)))
    ]
    let aad = try aadFor(fields)
    try require(aad.last == 10 && aad.filter { $0 == 10 }.count == 9, "LF framing")
    let secret = try checkedShared(sender, recipientPublic)
    let reverseSecret = try checkedShared(recipient, senderPublic)
    try require(secret == reverseSecret, "X25519 symmetry")

    var info = utf8("MirsaNativeRefresh/v3/key")
    info.append(0)
    info.append(sha(aad))
    let key = derive(secret, salt, info)
    let keyBytes = key.withUnsafeBytes { Data($0) }
    try require(keyBytes.count == 32, "AES key size")
    let nonce = try AES.GCM.Nonce(data: nonceBytes)
    let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
    try require(sealed.tag.count == 16 && sealed.ciphertext.count == plaintext.count,
                "GCM component sizes")
    let opened = try AES.GCM.open(sealed, using: key, authenticating: aad)
    try require(opened == plaintext, "roundtrip")
    try checkRequestBinding(opened, pending: requestID, envelope: requestID)

    var aeadRejectedMutations = 0
    // Every AAD field is independently authenticated, including public keys/hash.
    for index in fields.indices {
        var changed = fields
        changed[index].append("x")
        let badAAD = try aadFor(changed)
        try reject("AAD field \(index)") {
            _ = try AES.GCM.open(sealed, using: key, authenticating: badAAD)
        }
        aeadRejectedMutations += 1
    }
    try reject("nonce") {
        let badNonce = try AES.GCM.Nonce(data: flipped(nonceBytes))
        let badBox = try AES.GCM.SealedBox(nonce: badNonce, ciphertext: sealed.ciphertext, tag: sealed.tag)
        _ = try AES.GCM.open(badBox, using: key, authenticating: aad)
    }
    aeadRejectedMutations += 1
    try reject("ciphertext") {
        let badBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: flipped(sealed.ciphertext), tag: sealed.tag)
        _ = try AES.GCM.open(badBox, using: key, authenticating: aad)
    }
    aeadRejectedMutations += 1
    try reject("tag") {
        let badBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: sealed.ciphertext, tag: flipped(sealed.tag))
        _ = try AES.GCM.open(badBox, using: key, authenticating: aad)
    }
    aeadRejectedMutations += 1
    try require(aeadRejectedMutations == 12, "AEAD rejection count")
    try reject("zero X25519 public") {
        _ = try checkedShared(sender, Data(repeating: 0, count: 32))
    }
    var lowOrderOne = Data(repeating: 0, count: 32)
    lowOrderOne[0] = 1
    try reject("order-one X25519 public") { _ = try checkedShared(sender, lowOrderOne) }
    for index in fields.indices {
        var changed = fields
        changed[index].append("\n")
        try reject("LF injection \(index)") { _ = try aadFor(changed) }
    }
    for separator in ["\r", "\0"] {
        var changed = fields
        changed[4].append(contentsOf: separator)
        try reject("AAD control") { _ = try aadFor(changed) }
    }
    var oldFields = fields
    oldFields[0] = "MirsaNativeRefresh/v2"
    try reject("v2 AAD domain") {
        _ = try AES.GCM.open(sealed, using: key, authenticating: aadFor(oldFields))
    }
    var oldInfo = utf8("MirsaNativeRefresh/v2/key")
    oldInfo.append(0)
    oldInfo.append(sha(aad))
    let oldKey = derive(secret, salt, oldInfo)
    try reject("v2 HKDF domain") {
        _ = try AES.GCM.open(sealed, using: oldKey, authenticating: aad)
    }

    // Authentic AEAD with only plaintext.request_id changed must still reject.
    let differentID = "00" + String(requestID.dropFirst(2))
    let alteredText = String(decoding: plaintext, as: UTF8.self)
        .replacingOccurrences(of: requestID, with: differentID)
    let alteredPlaintext = utf8(alteredText)
    try require(alteredPlaintext != plaintext, "binding mutation changed bytes")
    let alteredBox = try AES.GCM.seal(alteredPlaintext, using: key, nonce: nonce, authenticating: aad)
    let alteredOpened = try AES.GCM.open(alteredBox, using: key, authenticating: aad)
    try require(alteredOpened == alteredPlaintext, "binding mutation AEAD valid")
    try reject("authenticated plaintext request ID") {
        try checkRequestBinding(alteredOpened, pending: requestID, envelope: requestID)
    }
    try reject("envelope request ID") {
        try checkRequestBinding(opened, pending: requestID, envelope: differentID)
    }
    try reject("pending request ID") {
        try checkRequestBinding(opened, pending: differentID, envelope: requestID)
    }

    // Length framing is network-order UInt64 and cannot merge adjacent fields.
    try require(hex(frame(Data())) == "0000000000000000", "empty frame")
    try require(hex(frame(Data([0xab]))) == "0000000000000001ab", "one-byte frame")
    var longExpected = Data([0, 0, 0, 0, 0, 0, 1, 0])
    longExpected.append(Data(repeating: 0, count: 256))
    try require(frame(Data(repeating: 0, count: 256)) == longExpected, "256-byte frame")
    let digestBytes = approval(aad, nonceBytes, sealed.ciphertext, sealed.tag)
    try require(digestBytes.count == 32, "approval digest length")
    for index in 0..<4 {
        var parts = [aad, nonceBytes, sealed.ciphertext, sealed.tag]
        parts[index] = try flipped(parts[index])
        try require(approval(parts[0], parts[1], parts[2], parts[3]) != digestBytes,
                    "approval mutation \(index)")
    }
    let digestHex = hex(digestBytes)
    let chars = Array(digestHex)
    var groups = [String]()
    for offset in stride(from: 0, to: chars.count, by: 4) {
        groups.append(String(chars[offset..<(offset + 4)]))
    }
    let display = groups.joined(separator: " ")
    try require(groups.count == 16 && groups.allSatisfy { $0.count == 4 },
                "display groups")
    try require(display.replacingOccurrences(of: " ", with: "") == digestHex,
                "display reconstruction")

    let output: [String: Any] = [
        "recipient_public": hex(recipientPublic), "sender_public": hex(senderPublic),
        "plaintext": hex(plaintext), "aad": hex(aad), "shared_secret": hex(secret),
        "info": hex(info), "key": hex(keyBytes), "ciphertext": hex(sealed.ciphertext),
        "tag": hex(sealed.tag), "digest": digestHex, "display": display,
        "aead_rejected_mutations": aeadRejectedMutations
    ]
    let json = try JSONSerialization.data(withJSONObject: output,
                                           options: [.sortedKeys, .prettyPrinted])
    FileHandle.standardOutput.write(json)
    FileHandle.standardOutput.write(utf8("\n"))
    FileHandle.standardError.write(utf8("Synthetic framing invariants and mutations passed; no schema/certificate/Apple trust coverage.\n"))
}
do {
    try run()
} catch {
    // Fixed message only; this program contains synthetic data, never credentials.
    fatalError("Synthetic Swift framing fixture failed")
}
