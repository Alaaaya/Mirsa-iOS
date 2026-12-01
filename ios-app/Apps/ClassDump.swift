import Foundation

/// Class dump for Mach-O executables and dylibs (patch #45): ObjC classes,
/// methods, protocols and ivars rendered as headers. Reads the arm64 slice
/// of fat binaries; FairPlay-encrypted binaries (cryptid != 0) are refused
/// with a clear message. Swift classes (names starting with _Tt) yield the
/// type name only, no methods. Everything is bounds-checked: a corrupt
/// pointer skips one entry, it never crashes the parse.
enum ClassDump {
    struct ObjCMethod: Equatable {
        let name: String          // selector, e.g. "doThing:withValue:"
        let types: String         // raw ObjC type encoding, e.g. "v24@0:8@16"
        let isClassMethod: Bool
    }
    struct ObjCProtocol: Equatable {
        let name: String
        let methods: [ObjCMethod] // instance + class + optional, in order
    }
    struct ObjCIvar: Equatable { let name: String; let type: String }
    struct ObjCClass: Equatable, Identifiable {
        let name: String
        let isSwift: Bool
        let superName: String?
        let methods: [ObjCMethod]
        let classMethods: [ObjCMethod]
        let protocols: [ObjCProtocol]
        let ivars: [ObjCIvar]
        var id: String { name }
    }
    struct DumpResult {
        let classes: [ObjCClass]
        let arch: String
    }
    enum Failure: Error {
        case notMachO, encrypted, unreadable
    }

    static let maxClasses = 2_000
    static let maxMethodsPerList = 1_000
    static let maxProtocolsPerClass = 64
    static let maxIvarsPerClass = 256
    static let maxHeaderBytes = 2 * 1024 * 1024

    // MARK: - parse

    static func dump(_ url: URL) throws -> DumpResult {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        guard data.count > 64 else { throw Failure.notMachO }
        func u32(_ o: Int, big: Bool = false) -> UInt32? {
            guard o >= 0, o + 4 <= data.count else { return nil }
            let v = data.subdata(in: o..<o + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            return big ? v.byteSwapped : v
        }
        func u64(_ o: Int) -> UInt64? {
            guard o >= 0, o + 8 <= data.count else { return nil }
            return data.subdata(in: o..<o + 8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        }
        var base = 0
        if u32(0) == 0xBEBAFECA { // fat: pick the arm64 slice
            guard let n = u32(4, big: true) else { throw Failure.notMachO }
            var found = false
            for i in 0..<min(Int(n), 16) {
                let e = 8 + i * 20
                guard let cpu = u32(e, big: true), let off = u32(e + 8, big: true) else { break }
                if cpu == 0x0100000C { base = Int(off); found = true; break }
            }
            guard found else { throw Failure.notMachO }
        }
        guard u32(base) == 0xFEEDFACF else { throw Failure.notMachO }
        guard let ncmds = u32(base + 16) else { throw Failure.notMachO }

        struct Segment { let vmaddr: UInt64, vmsize: UInt64, fileoff: UInt64, filesize: UInt64 }
        struct Section { let name: String, addr: UInt64, size: UInt64, offset: UInt32 }
        var segments: [Segment] = []
        var sections: [Section] = []
        var encrypted = false
        var off = base + 32
        for _ in 0..<Int(ncmds) {
            guard let cmd = u32(off), let size = u32(off + 4), size >= 8 else { break }
            if cmd == 0x2C { if let crypt = u32(off + 16), crypt != 0 { encrypted = true } }
            if cmd == 0x19 { // LC_SEGMENT_64
                guard let vmaddr = u64(off + 24), let vmsize = u64(off + 32),
                      let fileoff = u64(off + 40), let filesize = u64(off + 48),
                      let nsects = u32(off + 64) else { off += Int(size); continue }
                segments.append(Segment(vmaddr: vmaddr, vmsize: vmsize, fileoff: fileoff, filesize: filesize))
                var s = off + 72
                for _ in 0..<Int(nsects) {
                    guard s + 80 <= data.count else { break }
                    let name = String(decoding: data.subdata(in: s..<s + 16).prefix { $0 != 0 }, as: UTF8.self)
                    guard let addr = u64(s + 32), let sz = u64(s + 40), let foff = u32(s + 48) else { s += 80; continue }
                    sections.append(Section(name: name, addr: addr, size: sz, offset: foff))
                    s += 80
                }
            }
            off += max(Int(size), 8)
        }
        if encrypted { throw Failure.encrypted }

        func fileOffset(_ vmaddr: UInt64) -> Int? {
            for seg in segments where vmaddr >= seg.vmaddr && vmaddr < seg.vmaddr + seg.vmsize {
                let o = Int(seg.fileoff + (vmaddr - seg.vmaddr))
                guard o >= 0, o < data.count else { return nil }
                return o
            }
            return nil
        }
        func cString(_ vmaddr: UInt64) -> String? {
            guard let o = fileOffset(vmaddr) else { return nil }
            var end = o
            while end < data.count && end - o < 512 && data[end] != 0 { end += 1 }
            guard end < data.count, end > o else { return nil }
            return String(decoding: data.subdata(in: o..<end), as: UTF8.self)
        }
        func methodList(_ ptr: UInt64) -> [ObjCMethod] {
            guard ptr != 0, let o = fileOffset(ptr),
                  let entsizeAndFlags = u32(o), let count = u32(o + 4) else { return [] }
            let entsize = max(Int(entsizeAndFlags & 0xFFFF), 24)
            var out: [ObjCMethod] = []
            for i in 0..<min(Int(count), maxMethodsPerList) {
                let m = o + 8 + i * entsize
                guard let namePtr = u64(m), let typesPtr = u64(m + 8),
                      let sel = cString(namePtr), let types = cString(typesPtr) else { continue }
                out.append(ObjCMethod(name: sel, types: types, isClassMethod: false))
            }
            return out
        }
        func protocolList(_ ptr: UInt64) -> [ObjCProtocol] {
            guard ptr != 0, let o = fileOffset(ptr), let count = u64(o) else { return [] }
            var out: [ObjCProtocol] = []
            for i in 0..<min(Int(count), maxProtocolsPerClass) {
                guard let p = u64(o + 8 + i * 8), let po = fileOffset(p),
                      let namePtr = u64(po + 8), let name = cString(namePtr) else { continue }
                var methods: [ObjCMethod] = []
                for listOff in [24, 32, 40, 48] { // instance, class, optional instance, optional class
                    if let listPtr = u64(po + listOff) {
                        methods += methodList(listPtr).map { ObjCMethod(name: $0.name, types: $0.types, isClassMethod: listOff == 32 || listOff == 48) }
                    }
                }
                out.append(ObjCProtocol(name: name, methods: methods))
            }
            return out
        }
        func classRO(_ classPtr: UInt64) -> (name: String, methods: [ObjCMethod], protocols: [ObjCProtocol], ivars: [ObjCIvar])? {
            guard let co = fileOffset(classPtr), let dataPtr = u64(co + 32) else { return nil }
            let roPtr = dataPtr & 0xFFFF_FFFF_FFFF_FFF8
            guard let ro = fileOffset(roPtr), let namePtr = u64(ro + 24), let name = cString(namePtr) else { return nil }
            var methods: [ObjCMethod] = []
            if let listPtr = u64(ro + 32) { methods = methodList(listPtr) }
            var protocols: [ObjCProtocol] = []
            if let listPtr = u64(ro + 40) { protocols = protocolList(listPtr) }
            var ivars: [ObjCIvar] = []
            if let ivarPtr = u64(ro + 48), let io = fileOffset(ivarPtr),
               let entsize = u32(io), let count = u32(io + 4) {
                let stride = max(Int(entsize), 32)
                for i in 0..<min(Int(count), maxIvarsPerClass) {
                    let v = io + 8 + i * stride
                    guard let namePtr = u64(v + 8), let typePtr = u64(v + 16),
                          let n = cString(namePtr), let t = cString(typePtr) else { continue }
                    ivars.append(ObjCIvar(name: n, type: t))
                }
            }
            return (name, methods, protocols, ivars)
        }

        guard let classlist = sections.first(where: { $0.name == "__objc_classlist" }) else {
            // No ObjC classes at all (a plain C binary): a valid, empty dump.
            return DumpResult(classes: [], arch: "arm64")
        }
        let count = min(Int(classlist.size) / 8, maxClasses)
        var classes: [ObjCClass] = []
        for i in 0..<count {
            let entryOff = Int(classlist.offset) + i * 8
            guard let classPtr = u64(entryOff), classPtr != 0,
                  let ro = classRO(classPtr) else { continue }
            let isSwift = ro.name.hasPrefix("_Tt")
            var superName: String?
            if let co = fileOffset(classPtr), let superPtr = u64(co + 8), superPtr != 0 {
                superName = classRO(superPtr)?.name
            }
            var classMethods: [ObjCMethod] = []
            if !isSwift, let co = fileOffset(classPtr), let isaPtr = u64(co), isaPtr != 0, isaPtr != classPtr,
               let meta = classRO(isaPtr) {
                classMethods = meta.methods.map { ObjCMethod(name: $0.name, types: $0.types, isClassMethod: true) }
            }
            classes.append(ObjCClass(
                name: ro.name, isSwift: isSwift, superName: superName,
                methods: isSwift ? [] : ro.methods,
                classMethods: classMethods,
                protocols: isSwift ? [] : ro.protocols,
                ivars: isSwift ? [] : ro.ivars))
        }
        return DumpResult(classes: classes.sorted { $0.name < $1.name }, arch: "arm64")
    }

    // MARK: - headers

    /// ObjC type encoding -> a readable C type. Unknown or complex types
    /// fall back to `id`; the raw encoding is never shown in the header.
    static func readableType(_ encoding: String) -> String {
        var chars = Array(encoding)
        var idx = 0
        func parse() -> String {
            guard idx < chars.count else { return "id" }
            let c = chars[idx]; idx += 1
            switch c {
            case "v": return "void"
            case "@": return "id"
            case "#": return "Class"
            case ":": return "SEL"
            case "c": return "char"
            case "C": return "unsigned char"
            case "s": return "short"
            case "S": return "unsigned short"
            case "i": return "int"
            case "I": return "unsigned int"
            case "l": return "long"
            case "L": return "unsigned long"
            case "q": return "long long"
            case "Q": return "unsigned long long"
            case "f": return "float"
            case "d": return "double"
            case "B": return "BOOL"
            case "*": return "char *"
            case "^": return parse() + " *"
            case "{": // struct {name=fields} -> just the name
                var name = ""
                while idx < chars.count && chars[idx] != "=" && chars[idx] != "}" { name.append(chars[idx]); idx += 1 }
                var depth = 1
                while idx < chars.count && depth > 0 {
                    if chars[idx] == "{" { depth += 1 } else if chars[idx] == "}" { depth -= 1 }
                    idx += 1
                }
                return name.isEmpty ? "struct" : "struct " + name
            case "[": // array [nT] -> pointer to the element type
                while idx < chars.count && chars[idx].isNumber { idx += 1 }
                let t = parse()
                while idx < chars.count && chars[idx] != "]" { idx += 1 }
                if idx < chars.count { idx += 1 }
                return t + " *"
            case "(": // union (name=...) -> the name
                var name = ""
                while idx < chars.count && chars[idx] != "=" && chars[idx] != ")" { name.append(chars[idx]); idx += 1 }
                while idx < chars.count && chars[idx] != ")" { idx += 1 }
                if idx < chars.count { idx += 1 }
                return name.isEmpty ? "union" : "union " + name
            case "b": // bitfield bN
                while idx < chars.count && chars[idx].isNumber { idx += 1 }
                return "unsigned int"
            default:
                while idx < chars.count && chars[idx].isNumber { idx += 1 }
                return "id"
            }
        }
        return parse()
    }

    /// Parses a method type encoding into (return type, parameter types).
    /// The first two arguments are always self and _cmd and are dropped.
    static func methodSignature(_ types: String) -> (ret: String, args: [String]) {
        var chars = Array(types)
        var idx = 0
        func skipDigits() { while idx < chars.count && chars[idx].isNumber { idx += 1 } }
        func parseOne() -> String? {
            skipDigits()
            guard idx < chars.count else { return nil }
            let start = idx
            var out = ""
            // Reuse readableType on the remainder starting at idx.
            let rest = String(chars[idx...])
            out = readableType(rest)
            // Advance idx past the type we just consumed.
            idx = start
            let c = chars[idx]; idx += 1
            switch c {
            case "{", "(", "[": var depth = 1; while idx < chars.count && depth > 0 { if chars[idx] == "{" || chars[idx] == "(" || chars[idx] == "[" { depth += 1 } else if chars[idx] == "}" || chars[idx] == ")" || chars[idx] == "]" { depth -= 1 }; idx += 1 }
            case "^": _ = parseOne()
            case "b": while idx < chars.count && chars[idx].isNumber { idx += 1 }
            default: break
            }
            skipDigits()
            return out
        }
        guard let ret = parseOne() else { return ("id", []) }
        var args: [String] = []
        while let t = parseOne() { args.append(t) }
        // self + _cmd first.
        return (ret, Array(args.dropFirst(2)))
    }

    static func methodLine(_ m: ObjCMethod) -> String {
        let sig = methodSignature(m.types)
        let prefix = m.isClassMethod ? "+" : "-"
        let parts = m.name.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count <= 1 || m.name.last != ":" {
            return "\(prefix) (\(sig.ret))\(m.name);"
        }
        var line = "\(prefix) (\(sig.ret))"
        for (i, part) in parts.dropLast().enumerated() {
            let arg = i < sig.args.count ? sig.args[i] : "id"
            line += "\(part):(\(arg))arg\(i + 1) "
        }
        return line.trimmingCharacters(in: .whitespaces) + ";"
    }

    static func header(for cls: ObjCClass, binaryName: String) -> String {
        var out = "// \(cls.name).h — class dump of \(binaryName)\n"
        out += "#import <Foundation/Foundation.h>\n\n"
        if cls.isSwift {
            out += "// Swift type — methods are not dumped.\n"
            out += "@interface \(cls.name) : NSObject\n@end\n"
            return out
        }
        let supers = cls.superName ?? "NSObject"
        let protos = cls.protocols.map(\.name).joined(separator: ", ")
        out += "@interface \(cls.name) : \(supers)"
        if !protos.isEmpty { out += " <\(protos)>" }
        out += "\n"
        if !cls.ivars.isEmpty {
            out += "{\n"
            for iv in cls.ivars { out += "    \(readableType(iv.type)) \(iv.name);\n" }
            out += "}\n"
        }
        for m in cls.methods { out += methodLine(m) + "\n" }
        for m in cls.classMethods { out += methodLine(m) + "\n" }
        out += "@end\n"
        for p in cls.protocols {
            out += "\n@protocol \(p.name)\n"
            for m in p.methods { out += methodLine(m) + "\n" }
            out += "@end\n"
        }
        return out
    }

    static func combinedHeader(classes: [ObjCClass], binaryName: String) -> String {
        var out = "// \(binaryName) — class dump (\(classes.count) classes)\n"
        out += "#import <Foundation/Foundation.h>\n"
        var seenProtocols = Set<String>()
        for cls in classes {
            let h = header(for: cls, binaryName: binaryName)
            // The per-class header repeats its protocols; keep each protocol
            // block only once in the combined file.
            let lines = h.split(separator: "\n", omittingEmptySubsequences: false)
            var skip = false
            for line in lines {
                if line.hasPrefix("@protocol ") {
                    let name = String(line.dropFirst("@protocol ".count)).trimmingCharacters(in: .whitespaces)
                    if seenProtocols.contains(name) { skip = true; continue }
                    seenProtocols.insert(name)
                }
                if skip && line == "@end" { skip = false; continue }
                if skip { continue }
                out += line + "\n"
                if out.utf8.count > maxHeaderBytes {
                    out += "\n// …truncated (over 2 MB)\n"
                    return out
                }
            }
            out += "\n"
        }
        return out
    }
}
