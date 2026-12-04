import Foundation
import CryptoKit

// Independent V4 TYPED synthetic vector, authored from frozen contract85db8a5a
// and PUBLIC INPUTS ONLY. No producer code or expected outputs consulted.
// Never production authority. Deterministic seeds, cert and keys are PUBLIC tests.
// No app storage/channel/signing/installation or Apple authority API is called.
enum Rejected: Error { case invalid(String) }
func need(_ condition: Bool, _ name: String) throws {
    if !condition { throw Rejected.invalid(name) }
}
func utf(_ text: String) -> Data { Data(text.utf8) }
func hash(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }
func hex(_ bytes: Data) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
func unhex(_ text: String) throws -> Data {
    let a = Array(text.utf8)
    try need(a.count % 2 == 0, "hex length")
    func digit(_ b: UInt8) throws -> UInt8 {
        if b >= 48 && b <= 57 { return b - 48 }
        if b >= 97 && b <= 102 { return b - 87 }
        throw Rejected.invalid("hex alphabet")
    }
    var result = Data()
    for i in stride(from: 0, to: a.count, by: 2) {
        let high = try digit(a[i]); let low = try digit(a[i + 1])
        result.append((high << 4) | low)
    }
    return result
}
func integer(_ value: UInt64) -> Data {
    withUnsafeBytes(of: value.bigEndian) { Data($0) }
}
func frame(_ fields: [Data]) throws -> Data {
    var result = Data()
    for f in fields {
        try need(f.count <= Int(UInt32.max), "field bound")
        var size = UInt32(f.count).bigEndian
        withUnsafeBytes(of: &size) { result.append(contentsOf: $0) }
        result.append(f)
    }
    return result
}
func vector(_ fields: [Data]) throws -> Data {
    try frame([integer(UInt64(fields.count))] + fields)
}
func string(_ dictionary: [String: Any], _ key: String) throws -> String {
    guard let value = dictionary[key] as? String else { throw Rejected.invalid(key) }
    return value
}
func number(_ dictionary: [String: Any], _ key: String) throws -> UInt64 {
    guard let value = dictionary[key] as? NSNumber,
          CFGetTypeID(value) != CFBooleanGetTypeID(),
          value.stringValue.allSatisfy({ $0.isASCII && $0.isNumber }),
          let n = UInt64(value.stringValue) else { throw Rejected.invalid(key) }
    return n
}
func binary(_ dictionary: [String: Any], _ key: String) throws -> Data {
    try unhex(string(dictionary, key))
}
func b64(_ dictionary: [String: Any], _ key: String) throws -> Data {
    let text = try string(dictionary, key)
    guard let bytes = Data(base64Encoded: text), bytes.base64EncodedString() == text else {
        throw Rejected.invalid(key)
    }
    return bytes
}
func strings(_ dictionary: [String: Any], _ key: String) throws -> [String] {
    guard let values = dictionary[key] as? [String] else { throw Rejected.invalid(key) }
    try need(values.count <= 128 && Set(values).count == values.count, "group duplicate")
    for value in values {
        try need(!value.isEmpty && value.utf8.count <= 255 &&
            value.utf8.allSatisfy { b in
                (b >= 48 && b <= 57) || (b >= 65 && b <= 90) ||
                (b >= 97 && b <= 122) || b == 46 || b == 45
            }, "group grammar")
    }
    return values.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
}
func reject(_ operation: () throws -> Void) throws {
    var didReject = false
    do { try operation() } catch { didReject = true }
    try need(didReject, "mutation accepted")
}
import CoreFoundation
try need(CommandLine.arguments.count == 2, "inputs path required")
let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
try need(hex(hash(bytes)) == "73a4e94d4878a27228c80776f10449082a01b2db3b98750a6c5cbfd933e03ea6", "frozen input hash")
guard let input = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
    throw Rejected.invalid("input dictionary")
}
try need(try string(input, "contract_commit") == "85db8a5a29e7e05360aa5156bb8b01faa6b8d423", "contract")
let version = try number(input, "version")
try need(version == 4, "version")
let created = try number(input, "created_utc")
let expires = try number(input, "expires_utc")
try need(expires > created && expires - created <= 600, "lifetime")
let generation = try number(input, "generation")
let requestID = try binary(input, "request_id_hex")
let challenge = try binary(input, "challenge_hex")
let nonceBytes = try binary(input, "nonce_hex")
try need(requestID.count == 32 && challenge.count == 32 && nonceBytes.count == 12, "fixed sizes")
let certificate = try b64(input, "certificate_der_base64")
let privateKey = try b64(input, "private_key_pkcs8_der_base64")
let pairing = try b64(input, "pairing_xml_base64")
try need(!pairing.isEmpty && pairing.count <= 65536, "pairing bound")
try need(certificate.count <= 16384 && privateKey.count <= 16384, "DER bounds")
// This fixture transports real syntactically typed test DER. It does NOT assert
// a self-signed synthetic certificate is an authorized Apple developer identity.
let certificateHash = hash(certificate)
let policyHash = hash(utf(try string(input, "authority_policy_utf8")))
guard let unsorted = input["inventory"] as? [[String: Any]], !unsorted.isEmpty,
      unsorted.count <= 128 else { throw Rejected.invalid("inventory") }
let sorted = try unsorted.map { (try string($0, "relative_path"), $0) }.sorted {
    Array($0.0.utf8).lexicographicallyPrecedes(Array($1.0.utf8))
}
try need(Set(sorted.map { $0.0 }).count == sorted.count && sorted.filter { $0.0 == "." }.count == 1,
    "complete unique inventory fixture")
var codeEntries = [Data]()
var groupEntries = [Data]()
for (path, node) in sorted {
    let kind = try string(node, "kind")
    try need(["main", "extension", "framework", "executable"].contains(kind), "code kind")
    let entitlements = try binary(node, "entitlements_der_digest_hex")
    try need(entitlements.isEmpty || entitlements.count == 32, "entitlement digest")
    let directory = try binary(node, "code_directory_digest_hex")
    try need(directory.count == 32 && string(node, "code_directory_algorithm") == "sha256", "code digest")
    let entry = try frame([
        utf(path), utf(kind), utf(string(node, "bundle_id")),
        utf(string(node, "executable_relative_path")),
        utf(string(node, "application_identifier")), utf(string(node, "team_id")),
        utf(string(node, "code_directory_algorithm")), directory, entitlements, certificateHash
    ])
    codeEntries.append(entry)
    let keychain = try strings(node, "keychain_groups").map(utf)
    let application = try strings(node, "application_groups").map(utf)
    groupEntries.append(try frame([utf(path), vector(keychain), vector(application)]))
}
let codeInventory = try vector(codeEntries)
let groupInventory = try vector(groupEntries)
let targetManifest = try frame([
    utf("MirsaNativeRefresh/v4/target-identity"), integer(4), policyHash,
    utf(string(input, "bundle_id")), utf(string(input, "team_id")),
    utf(string(input, "application_identifier")), certificateHash,
    codeInventory, groupInventory
])
try need(targetManifest.count <= 131072, "target bound")
let target = hash(targetManifest)
let hostSeed = try binary(input, "host_seed_hex")
let peerSeed = try binary(input, "peer_seed_hex")
let hostPublic = try Curve25519.Signing.PrivateKey(rawRepresentation: hostSeed).publicKey.rawRepresentation
let peerPublic = try Curve25519.Signing.PrivateKey(rawRepresentation: peerSeed).publicKey.rawRepresentation
try need(hostPublic == binary(input, "host_public_hex") && peerPublic == binary(input, "peer_public_hex"), "Ed25519 inputs")
let pairingPolicy = hash(utf(try string(input, "trusted_pairing_policy_utf8")))
let authorityManifest = try frame([
    utf("MirsaNativeRefresh/v4/producer-authority"), integer(4), pairingPolicy,
    hostPublic, utf(string(input, "host_identifier")), peerPublic,
    utf(string(input, "peer_identifier")), utf(string(input, "device_id"))
])
let authority = hash(authorityManifest)
let sender = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: binary(input, "sender_x25519_private_hex"))
let recipient = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: binary(input, "recipient_x25519_private_hex"))
let senderPublic = sender.publicKey.rawRepresentation
let recipientPublic = recipient.publicKey.rawRepresentation
let request = try frame([
    utf("MirsaNativeRefresh/v4/request"), integer(4), requestID, integer(generation),
    challenge, recipientPublic, integer(created), integer(expires), authority, target
])
let aad = try frame([
    utf("MirsaNativeRefresh/v4/aad"), request, senderPublic,
    utf(string(input, "device_id")), target, authority
])
let account = try string(input, "account_utf8")
try need(!account.isEmpty && account.utf8.count <= 320 &&
    !account.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }, "account")
let plaintext = try frame([
    utf("MirsaNativeRefresh/v4/payload"), requestID, integer(generation), challenge,
    utf(string(input, "device_id")), authority, target, pairing, certificate, privateKey, utf(account)
])
try need(plaintext.count <= 262144 && request.count <= 4096, "payload bound")
let shared = try recipient.sharedSecretFromKeyAgreement(with: sender.publicKey)
let sharedOther = try sender.sharedSecretFromKeyAgreement(with: recipient.publicKey)
try need(shared.withUnsafeBytes { Data($0) } == sharedOther.withUnsafeBytes { Data($0) }, "shared agreement")
let info = try frame([utf("MirsaNativeRefresh/v4/key"), hash(aad)])
let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: requestID,
    sharedInfo: info, outputByteCount: 32)
let nonce = try AES.GCM.Nonce(data: nonceBytes)
let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
let envelope = try frame([
    utf("MirsaNativeRefresh/v4/envelope"), aad, nonceBytes, sealed.ciphertext, sealed.tag
])
try need(envelope.count <= 524288, "envelope bound")
let opened = try AES.GCM.open(sealed, using: key, authenticating: aad)
try need(opened == plaintext, "typed roundtrip")
// Real AEAD adversarial checks. Framing/typed/authority boundaries have separate
// native tests; synthetic success MUST NOT feed a production capability factory.
for i in [0, aad.count / 2, aad.count - 1] {
    var changed = aad; changed[i] ^= 1
    try reject { _ = try AES.GCM.open(sealed, using: key, authenticating: changed) }
}
for i in [0, sealed.ciphertext.count / 2, sealed.ciphertext.count - 1] {
    var changed = sealed.ciphertext; changed[changed.index(changed.startIndex, offsetBy: i)] ^= 1
    try reject {
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: changed, tag: sealed.tag)
        _ = try AES.GCM.open(box, using: key, authenticating: aad)
    }
}
var badTag = sealed.tag; badTag[badTag.startIndex] ^= 1
try reject {
    let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: sealed.ciphertext, tag: badTag)
    _ = try AES.GCM.open(box, using: key, authenticating: aad)
}
var badNonce = nonceBytes; badNonce[0] ^= 1
try reject {
    let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: badNonce),
        ciphertext: sealed.ciphertext, tag: sealed.tag)
    _ = try AES.GCM.open(box, using: key, authenticating: aad)
}
let output: [String: String] = [
    "scope": "SYNTHETIC TYPED V4 ONLY, NEVER PRODUCTION AUTHORITY",
    "target_manifest_hex": hex(targetManifest),
    "target_digest_hex": hex(target),
    "authority_manifest_hex": hex(authorityManifest),
    "producer_authority_hex": hex(authority),
    "sender_public_hex": hex(senderPublic),
    "recipient_public_hex": hex(recipientPublic),
    "request_hex": hex(request),
    "aad_hex": hex(aad),
    "shared_hex": shared.withUnsafeBytes { hex(Data($0)) },
    "key_hex": key.withUnsafeBytes { hex(Data($0)) },
    "plaintext_hex": hex(plaintext),
    "plaintext_sha256": hex(hash(plaintext)),
    "ciphertext_hex": hex(sealed.ciphertext),
    "tag_hex": hex(sealed.tag),
    "envelope_hex": hex(envelope),
    "aead_mutations_rejected": "8"
]
let json = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
FileHandle.standardOutput.write(json)
FileHandle.standardOutput.write(Data([10]))
