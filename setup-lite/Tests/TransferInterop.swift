import Foundation
import CryptoKit

@main
struct TransferInterop {
    static func main() throws {
        var checks = 0
        func check(_ condition: Bool) { precondition(condition); checks += 1 }
        func rejects(_ body: () throws -> Void) {
            do { try body(); fatalError("accepted invalid transfer") } catch { checks += 1 }
        }
        func encoded(_ o: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject:o,options:[.sortedKeys]) }
        let fixture = try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))) as! [String:Any]
        let key = Data(base64Encoded:fixture["receiver_private_key"] as! String)!
        let raw = Data(base64Encoded:fixture["challenge"] as! String)!
        let expected = Data(base64Encoded:fixture["payload"] as! String)!
        let envelope = try encoded(fixture["envelope"] as! [String:Any])
        let c = try JSONSerialization.jsonObject(with:raw) as! [String:Any]
        let team = c["team"] as! String, prefix = c["prefix"] as! String
        let now = (c["created_at"] as! NSNumber).int64Value
        func decrypt(_ e: Data = Data(), challenge: Data? = nil, k: Data? = nil, t: String? = nil, at: Int64? = nil) throws -> Data {
            try TransferCrypto.open(envelope:e.isEmpty ? envelope : e,raw:challenge ?? raw,privateKey:k ?? key,team:t ?? team,prefix:prefix,now:at ?? now)
        }
        check(try decrypt() == expected)
        var e = fixture["envelope"] as! [String:Any]
        var ct = Data(base64Encoded:e["ciphertext"] as! String)!; ct[0] ^= 1; e["ciphertext"] = ct.base64EncodedString()
        rejects { _ = try decrypt(encoded(e)) }
        rejects { _ = try decrypt(k:P256.KeyAgreement.PrivateKey().rawRepresentation) }
        rejects { _ = try decrypt(t:"WRONG12345") }
        rejects { _ = try decrypt(at:now + 600) }
        rejects { _ = try decrypt(at:now - 1) }
        e = fixture["envelope"] as! [String:Any]; e["unknown"] = 1
        rejects { _ = try decrypt(encoded(e)) }
        e = fixture["envelope"] as! [String:Any]; e["schema"] = true
        rejects { _ = try decrypt(encoded(e)) }
        var other = c; other["nonce"] = Data(repeating:42,count:32).base64EncodedString()
        rejects { _ = try decrypt(challenge:encoded(other)) }
        other = c; other["created_at"] = Int64.min; other["expires_at"] = Int64.max
        rejects { _ = try TransferCrypto.challenge(encoded(other),team:team,prefix:prefix,now:now) }
        other = c; other["schema"] = 1.5
        rejects { _ = try TransferCrypto.challenge(encoded(other),team:team,prefix:prefix,now:now) }
        other = c; other["extra"] = "no"
        rejects { _ = try TransferCrypto.challenge(encoded(other),team:team,prefix:prefix,now:now) }
        let duplicate = Data(("{\"schema\":1," + String(data:envelope,encoding:.utf8)!.dropFirst()).utf8)
        rejects { _ = try decrypt(duplicate) }
        // Injectable atomic persistence proves failures preserve the prior import and nonce is in same write.
        var persisted: Data? = nil
        let payload = String(data:expected,encoding:.utf8)!
        try TransferCrypto.commit(payload:payload,nonce:"old",previous:nil) { persisted = $0 }
        let old = persisted
        rejects { try TransferCrypto.commit(payload:payload,nonce:"new",previous:persisted) { _ in throw TransferCrypto.Failure.invalid } }
        check(persisted == old)
        try TransferCrypto.commit(payload:payload,nonce:"new",previous:persisted) { persisted = $0 }
        let committed = try JSONSerialization.jsonObject(with:persisted!) as! [String:Any]
        check(committed["consumed_nonce"] as? String == "new")
        check(committed["payload"] as? String == payload)
        // Crash before retirement leaves state, but the committed marker rejects replay.
        rejects { try TransferCrypto.commit(payload:payload,nonce:"new",previous:persisted) { persisted = $0 } }
        print("Swift secure-transfer interop checks passed (\(checks))")
    }
}
