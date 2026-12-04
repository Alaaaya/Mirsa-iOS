import Foundation

// The wire decoder conveys no source, installed-target or credential authority.
// Bounds are checked against the remaining input BEFORE making any field copy.
enum MirsaNativeHandoffWire {
    enum Failure: Error { case bound, malformed, identity, expired }
    struct Reader {
        private let bytes: Data
        private var offset = 0
        init(_ bytes: Data, limit: Int) throws {
            guard bytes.count <= limit else { throw Failure.bound }
            self.bytes = Data(bytes)
        }
        mutating func field(_ limit: Int) throws -> Data {
            guard bytes.count - offset >= 4 else { throw Failure.malformed }
            var count: UInt32 = 0
            for i in 0..<4 { count = (count << 8) | UInt32(bytes[offset + i]) }
            offset += 4
            guard UInt64(count) <= UInt64(limit), UInt64(count) <= UInt64(bytes.count - offset) else {
                throw Failure.bound
            }
            let end = offset + Int(count)
            defer { offset = end }
            return bytes.subdata(in: offset..<end)
        }
        mutating func exact(_ expected: Data) throws {
            guard try field(expected.count) == expected else { throw Failure.malformed }
        }
        mutating func fixed(_ count: Int) throws -> Data {
            let result = try field(count)
            guard result.count == count else { throw Failure.malformed }
            return result
        }
        mutating func integer() throws -> UInt64 {
            try fixed(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        func finish() throws { guard offset == bytes.count else { throw Failure.malformed } }
    }
    static func framed(_ fields: [Data], limit: Int) throws -> Data {
        guard limit >= 0 else { throw Failure.bound }
        var result = Data()
        for field in fields {
            guard field.count <= Int(UInt32.max), limit >= 4,
                  result.count <= limit - 4, field.count <= limit - 4 - result.count else {
                throw Failure.bound
            }
            let n = UInt32(field.count)
            result.append(contentsOf: [UInt8(n >> 24), UInt8((n >> 16) & 255), UInt8((n >> 8) & 255), UInt8(n & 255)])
            result.append(field)
        }
        return result
    }
    static func integer(_ value: UInt64) -> Data {
        var big = value.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }
    static func asciiIdentifier(_ data: Data) throws -> String {
        guard !data.isEmpty, data.count <= 128,
              data.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 }),
              let value = String(data: data, encoding: .ascii) else { throw Failure.identity }
        return value
    }
    private static func nonzero32(_ bytes: Data) throws {
        guard bytes.count == 32, bytes.contains(where: { $0 != 0 }) else { throw Failure.identity }
    }
    struct Request: Equatable {
        let raw: Data
        let id: Data
        let generation: UInt64
        let challenge: Data
        let recipient: Data
        let created: UInt64
        let expires: UInt64
        let authority: Data
        let target: Data
        init(_ raw: Data) throws {
            var r = try Reader(raw, limit: 4096)
            try r.exact(Data("MirsaNativeRefresh/v4/request".utf8))
            guard try r.integer() == 4 else { throw Failure.malformed }
            id = try r.fixed(32)
            generation = try r.integer()
            challenge = try r.fixed(32)
            recipient = try r.fixed(32)
            created = try r.integer()
            expires = try r.integer()
            authority = try r.fixed(32)
            target = try r.fixed(32)
            try r.finish()
            for value in [id, challenge, recipient, authority, target] { try nonzero32(value) }
            let (maximum, overflow) = created.addingReportingOverflow(600)
            guard generation != 0, !overflow, created < expires, expires <= maximum else {
                throw Failure.expired
            }
            self.raw = Data(raw)
        }
        func checkTime(utc: UInt64, monotonic: TimeInterval, localDeadline: TimeInterval) throws {
            let (future, overflow) = utc.addingReportingOverflow(30)
            guard (overflow || created <= future), utc < expires,
                  monotonic.isFinite, localDeadline.isFinite, monotonic >= 0,
                  monotonic < localDeadline else { throw Failure.expired }
        }
    }
    struct Envelope {
        let request: Request
        let aad: Data
        let sender: Data
        let device: String
        let nonce: Data
        let ciphertext: Data
        let tag: Data
        init(_ raw: Data, expected: Request) throws {
            var outer = try Reader(raw, limit: 524288)
            try outer.exact(Data("MirsaNativeRefresh/v4/envelope".utf8))
            aad = try outer.field(5120)
            var inner = try Reader(aad, limit: 5120)
            try inner.exact(Data("MirsaNativeRefresh/v4/aad".utf8))
            request = try Request(inner.field(4096))
            sender = try inner.fixed(32)
            device = try asciiIdentifier(inner.field(128))
            let target = try inner.fixed(32)
            let authority = try inner.fixed(32)
            try inner.finish()
            guard request == expected, target == expected.target, authority == expected.authority else {
                throw Failure.identity
            }
            try nonzero32(sender)
            nonce = try outer.fixed(12)
            ciphertext = try outer.field(262144)
            guard !ciphertext.isEmpty else { throw Failure.malformed }
            tag = try outer.fixed(16)
            try outer.finish()
        }
    }
}
