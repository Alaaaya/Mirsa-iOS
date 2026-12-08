import Foundation

/// Byte-only editing. Never maps executable memory or loads the inspected library.
enum FileTools43MachO {
    enum Failure: String, LocalizedError {
        case malformed = "Malformed or unsupported executable layout."
        case noSpace = "Not enough verified header space. Use a shorter path or remove a dependency first."
        case invalidPath = "Enter a UTF-8 library path without NUL or control characters (maximum 4096 bytes)."
        case stale = "The selected dependency no longer exists."
        var errorDescription: String? { rawValue }
    }
    enum Kind: String, CaseIterable, Identifiable {
        case load, weak, reexport, lazy, upward
        var id: String { rawValue }
        var command: UInt32 {
            switch self {
            case .load: return 0xC
            case .weak: return 0x80000018
            case .reexport: return 0x8000001F
            case .lazy: return 0x20
            case .upward: return 0x80000023
            }
        }
        init?(command: UInt32) {
            guard let value = Self.allCases.first(where: { $0.command == command }) else { return nil }
            self = value
        }
    }
    struct Dependency: Identifiable {
        let id: Int // Actual load-command index, not a name or a deduplicated list index.
        let path: String
        let kind: Kind
    }
    struct Slice: Identifiable {
        let id: Int
        let offset: Int
        let size: Int
        let header: Int
        let commands: [Data]
        let dependencies: [Dependency]
        let capacity: Int
        let cpu: UInt32
    }
    static func u32(_ data: Data, _ offset: Int, big: Bool = false) throws -> UInt32 {
        guard offset >= 0, offset <= data.count - 4 else { throw Failure.malformed }
        var value: UInt32 = 0
        for i in 0..<4 {
            let byte = UInt32(data[data.startIndex + offset + i])
            let shift = UInt32((big ? 3 - i : i) * 8)
            value |= byte << shift
        }
        return value
    }
    private static func u64(_ data: Data, _ offset: Int) throws -> UInt64 {
        UInt64(try u32(data, offset)) | (UInt64(try u32(data, offset + 4)) << 32)
    }
    private static func put(_ value: UInt32, into data: inout Data, at offset: Int) {
        for i in 0..<4 { data[offset + i] = UInt8(truncatingIfNeeded: value >> UInt32(i * 8)) }
    }
    static func inspect(_ data: Data) throws -> [Slice] {
        guard data.count >= 32, data.count <= 256 * 1024 * 1024 else { throw Failure.malformed }
        var ranges: [(Int, Int)] = []
        if try u32(data, 0, big: true) == 0xCAFEBABE {
            let count = Int(try u32(data, 4, big: true))
            guard count > 0, count <= 16, 8 + count * 20 <= data.count else { throw Failure.malformed }
            for i in 0..<count {
                let at = 8 + i * 20
                let offset = Int(try u32(data, at + 8, big: true))
                let size = Int(try u32(data, at + 12, big: true))
                guard size >= 32, offset >= 8 + count * 20, offset <= data.count - size,
                      !ranges.contains(where: { offset < $0.0 + $0.1 && $0.0 < offset + size }) else { throw Failure.malformed }
                ranges.append((offset, size))
            }
        } else { ranges = [(0, data.count)] }
        return try ranges.enumerated().map { (index: Int, range: (Int, Int)) throws -> Slice in
            let bytes = data.subdata(in: range.0..<(range.0 + range.1))
            let magic = try u32(bytes, 0)
            guard magic == 0xFEEDFACF || magic == 0xFEEDFACE else { throw Failure.malformed }
            let is64 = magic == 0xFEEDFACF
            let header = is64 ? 32 : 28
            let count = Int(try u32(bytes, 16)), size = Int(try u32(bytes, 20))
            guard count <= 4096, size <= 4 * 1024 * 1024, header + size <= bytes.count else { throw Failure.malformed }
            var commands: [Data] = [], dependencies: [Dependency] = []
            var cursor = header
            // Never infer free space from zero bytes alone.
            var firstContent: Int?
            var growthVerified = true
            func bound(_ off: UInt64, _ length: UInt64) throws {
                guard off <= UInt64(bytes.count), length <= UInt64(bytes.count) - off else { throw Failure.malformed }
                if off > 0, length > 0 { firstContent = min(firstContent ?? bytes.count, Int(off)) }
            }
            for ci in 0..<count {
                guard cursor + 8 <= header + size else { throw Failure.malformed }
                let cmd = try u32(bytes, cursor), length = Int(try u32(bytes, cursor + 4))
                guard length >= 8, length % (is64 ? 8 : 4) == 0, length <= header + size - cursor else { throw Failure.malformed }
                let command = bytes.subdata(in: cursor..<(cursor + length))
                if let kind = Kind(command: cmd) {
                    guard length >= 24 else { throw Failure.malformed }
                    let start = Int(try u32(command, 8))
                    guard start >= 24, start < length,
                          let end = command[start...].firstIndex(of: 0),
                          let path = String(data: command.subdata(in: start..<end), encoding: .utf8) else { throw Failure.malformed }
                    dependencies.append(Dependency(id: ci, path: path, kind: kind))
                }
                if cmd == 0x19 || cmd == 0x1 {
                    let wide = cmd == 0x19, base = wide ? 72 : 56, sectionSize = wide ? 80 : 68
                    guard length >= base else { throw Failure.malformed }
                    let nsects = Int(try u32(command, wide ? 64 : 48))
                    guard nsects <= (length - base) / sectionSize, base + nsects * sectionSize == length else { throw Failure.malformed }
                    let fileoff = wide ? try u64(command, 40) : UInt64(try u32(command, 32))
                    let filesize = wide ? try u64(command, 48) : UInt64(try u32(command, 36))
                    try bound(fileoff, filesize)
                    for si in 0..<nsects {
                        let s = base + si * sectionSize
                        let flags = try u32(command, s + (wide ? 64 : 56)) & 0xFF
                        // Relocations are file-backed even for a zero-fill section. Each
                        // record is eight bytes; widen before multiplying the UInt32 count.
                        let reloff = UInt64(try u32(command, s + (wide ? 56 : 48)))
                        let nreloc = UInt64(try u32(command, s + (wide ? 60 : 52)))
                        if nreloc > 0 {
                            guard reloff > 0 else { throw Failure.malformed }
                        }
                        try bound(reloff, nreloc * 8)
                        if flags == 1 || flags == 0xC || flags == 0x12 { continue } // zero-fill has no file bytes
                        let off = UInt64(try u32(command, s + (wide ? 48 : 40)))
                        let len = wide ? try u64(command, s + 40) : UInt64(try u32(command, s + 36))
                        if len > 0 {
                            guard off > 0 else { throw Failure.malformed }
                            try bound(off, len)
                        }
                    }
                }
                // Linkedit data also bounds header growth, even in sectionless binaries.
                if [UInt32(0x1D), 0x1E, 0x26, 0x29, 0x2B, 0x80000033, 0x80000034].contains(cmd) {
                    guard length >= 16 else { throw Failure.malformed }
                    try bound(UInt64(try u32(command, 8)), UInt64(try u32(command, 12)))
                }
                if cmd == 0x2 { // symbol and string tables
                    guard length == 24 else { throw Failure.malformed }
                    try bound(UInt64(try u32(command, 8)), UInt64(try u32(command, 12)) * (is64 ? 16 : 12))
                    try bound(UInt64(try u32(command, 16)), UInt64(try u32(command, 20)))
                } else if cmd == 0x22 || cmd == 0x80000022 { // dyld byte streams
                    guard length == 48 else { throw Failure.malformed }
                    for at in stride(from: 8, to: 48, by: 8) {
                        try bound(UInt64(try u32(command, at)), UInt64(try u32(command, at + 4)))
                    }
                } else if cmd == 0xB { // dynamic symbol auxiliary tables
                    guard length == 80 else { throw Failure.malformed }
                    for (off, unit) in [(32, 8), (40, is64 ? 56 : 52), (48, 4), (56, 4), (64, 8), (72, 8)] {
                        try bound(UInt64(try u32(command, off)), UInt64(try u32(command, off + 4)) * UInt64(unit))
                    }
                } else if cmd == 0x21 || cmd == 0x2C {
                    guard length >= 20 else { throw Failure.malformed }
                    try bound(UInt64(try u32(command, 8)), UInt64(try u32(command, 12)))
                } else if Kind(command: cmd) == nil &&
                    ![UInt32(0x1), 0x19, 0xD, 0xE, 0xF, 0x1B, 0x8000001C,
                      0x24, 0x25, 0x2F, 0x30, 0x32, 0x2A, 0x80000028,
                      0x1D, 0x1E, 0x26, 0x29, 0x2B, 0x80000033, 0x80000034].contains(cmd) {
                    // Unknown commands can contain file offsets. Permit equal-size edits/removal,
                    // but do not assume their zero-valued payload is disposable padding.
                    growthVerified = false
                }
                commands.append(command)
                cursor += length
            }
            guard cursor == header + size else { throw Failure.malformed }
            let boundary = firstContent ?? (header + size)
            guard boundary >= header + size else { throw Failure.malformed }
            // Only verified zero padding between load commands and the first data range is writable.
            var end = header + size
            while growthVerified, end < boundary, bytes[end] == 0 { end += 1 }
            return Slice(id: index, offset: range.0, size: range.1, header: header, commands: commands,
                         dependencies: dependencies, capacity: end - header, cpu: try u32(bytes, 4))
        }
    }
    /// A nil command adds; a nil path removes. Fat slice offsets/sizes never change.
    static func edit(_ data: Data, slice index: Int, command: Int?, path: String?, kind: Kind = .load) throws -> Data {
        let slices = try inspect(data)
        guard slices.indices.contains(index) else { throw Failure.stale }
        let slice = slices[index]
        var commands = slice.commands
        if let command {
            guard slice.dependencies.contains(where: { $0.id == command }) else { throw Failure.stale }
        }
        if let path {
            guard !path.isEmpty, path.utf8.count <= 4096,
                  !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw Failure.invalidPath }
            let alignment = slice.header == 32 ? 8 : 4
            let size = ((24 + path.utf8.count + 1 + alignment - 1) / alignment) * alignment
            var replacement = Data(repeating: 0, count: size)
            if let command { replacement.replaceSubrange(12..<24, with: commands[command][12..<24]) }
            put(kind.command, into: &replacement, at: 0)
            put(UInt32(size), into: &replacement, at: 4)
            put(24, into: &replacement, at: 8)
            replacement.replaceSubrange(24..<(24 + path.utf8.count), with: path.utf8)
            if let command { commands[command] = replacement } else { commands.append(replacement) }
        } else {
            guard let command else { throw Failure.stale }
            commands.remove(at: command)
        }
        let joined = commands.reduce(into: Data()) { $0.append($1) }
        guard commands.count <= 4096, joined.count <= slice.capacity else { throw Failure.noSpace }
        let oldSize = slice.commands.reduce(0) { $0 + $1.count }
        var result = data
        let start = slice.offset + slice.header, span = max(oldSize, joined.count)
        result.replaceSubrange(start..<(start + span), with: joined + Data(repeating: 0, count: span - joined.count))
        put(UInt32(commands.count), into: &result, at: slice.offset + 16)
        put(UInt32(joined.count), into: &result, at: slice.offset + 20)
        _ = try inspect(result)
        return result
    }
}
