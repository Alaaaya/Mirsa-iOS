#!/usr/bin/env python3
"""Compile and run actual production parser/editor, lexical engine and SVG safety policy."""
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CHECKS = r'''
import Foundation
func put(_ n: UInt32, _ d: inout Data, _ o: Int, big: Bool = false) {
    for i in 0..<4 { d[o+i] = UInt8(truncatingIfNeeded: n >> UInt32((big ? 3-i : i)*8)) }
}
func fails(_ name: String, _ f: () throws -> Void) {
    do { try f(); fatalError("accepted " + name) } catch {}
}
var checks = 0
func check(_ value: Bool, _ name: String) {
    precondition(value, name); checks += 1
}
func fixture(wide: Bool = true, boundary: Int = 512) -> Data {
    var d = Data(repeating: 0, count: 1024)
    let header = wide ? 32 : 28, cmd = wide ? 152 : 124
    put(wide ? 0xFEEDFACF : 0xFEEDFACE, &d, 0)
    put(wide ? 0x0100000C : 12, &d, 4)
    put(2, &d, 12); put(1, &d, 16); put(UInt32(cmd), &d, 20)
    put(wide ? 0x19 : 1, &d, header); put(UInt32(cmd), &d, header+4)
    put(1024, &d, header + (wide ? 48 : 36)) // segment covers file
    put(1, &d, header + (wide ? 64 : 48)) // one section
    let section = header + (wide ? 72 : 56)
    put(100, &d, section + (wide ? 40 : 36))
    put(UInt32(boundary), &d, section + (wide ? 48 : 40))
    for i in boundary..<(boundary+100) { d[i] = UInt8(i % 251 + 1) }
    return d
}
let base = fixture()
let added = try FileTools43MachO.edit(base, slice: 0, command: nil, path: "@rpath/Example.dylib", kind: .weak)
let report = try FileTools43MachO.inspect(added)
check(report[0].dependencies.count == 1, "add")
check(report[0].dependencies[0].kind == .weak, "weak")
check(report[0].dependencies[0].path == "@rpath/Example.dylib", "path")
check(added.count == base.count && added[512...] == base[512...], "data preservation")
let edited = try FileTools43MachO.edit(added, slice: 0, command: report[0].dependencies[0].id, path: "/usr/lib/Changed.dylib", kind: .reexport)
let next = try FileTools43MachO.inspect(edited)
check(next[0].dependencies[0].kind == .reexport, "change kind")
let removed = try FileTools43MachO.edit(edited, slice: 0, command: next[0].dependencies[0].id, path: nil)
check(try FileTools43MachO.inspect(removed)[0].dependencies.isEmpty, "remove")
check(removed[512...] == base[512...], "remove preserves contents")
for kind in FileTools43MachO.Kind.allCases {
    let output = try FileTools43MachO.edit(base, slice: 0, command: nil, path: "/x", kind: kind)
    check(try FileTools43MachO.inspect(output)[0].dependencies[0].kind == kind, "all kinds")
}
let small = fixture(wide: false)
check(try FileTools43MachO.inspect(FileTools43MachO.edit(small, slice: 0, command: nil, path: "/x"))[0].dependencies.count == 1, "32 bit")
fails("no slack") { _ = try FileTools43MachO.edit(fixture(boundary: 184), slice: 0, command: nil, path: "/x") }
fails("large path") { _ = try FileTools43MachO.edit(base, slice: 0, command: nil, path: String(repeating: "a", count: 4097)) }
fails("nul") { _ = try FileTools43MachO.edit(base, slice: 0, command: nil, path: "/a\0b") }
fails("newline") { _ = try FileTools43MachO.edit(base, slice: 0, command: nil, path: "/a\nb") }
fails("stale index") { _ = try FileTools43MachO.edit(base, slice: 0, command: 0, path: "/x") }
fails("stale slice") { _ = try FileTools43MachO.edit(base, slice: 4, command: nil, path: "/x") }
fails("empty path") { _ = try FileTools43MachO.edit(base, slice: 0, command: nil, path: "") }
var dirty = base; dirty[190] = 42
fails("nonzero padding") { _ = try FileTools43MachO.edit(dirty, slice: 0, command: nil, path: "/long/path") }
var malformed = base; put(UInt32.max, &malformed, 20)
fails("oversized commands") { _ = try FileTools43MachO.inspect(malformed) }
malformed = base; put(0, &malformed, 36)
fails("zero command size") { _ = try FileTools43MachO.inspect(malformed) }
malformed = base; put(1, &malformed, 32 + 72 + 48)
fails("overlapping section") { _ = try FileTools43MachO.inspect(malformed) }
var fat = Data(repeating: 0, count: 4096)
put(0xCAFEBABE, &fat, 0, big: true); put(2, &fat, 4, big: true)
put(1024, &fat, 16, big: true); put(1024, &fat, 20, big: true)
put(2048, &fat, 36, big: true); put(1024, &fat, 40, big: true)
fat.replaceSubrange(1024..<2048, with: base)
fat.replaceSubrange(2048..<3072, with: base)
let fatEdit = try FileTools43MachO.edit(fat, slice: 1, command: nil, path: "/fat")
check(fatEdit[0..<2048] == fat[0..<2048], "other fat slice unchanged")
check(try FileTools43MachO.inspect(fatEdit)[1].dependencies.count == 1, "fat edited")
put(1024, &fat, 36, big: true)
fails("overlapping fat slices") { _ = try FileTools43MachO.inspect(fat) }
// Relocation tables are payload, including on zero-fill sections. Preserve zero
// records too: zero bytes are not proof that header growth may overwrite a table.
for wide in [true, false] {
    let section = (wide ? 32 + 72 : 28 + 56)
    let ro = section + (wide ? 56 : 48), rn = section + (wide ? 60 : 52)
    for zeroFill in [false, true] {
        var reloc = fixture(wide: wide)
        put(192, &reloc, ro); put(1, &reloc, rn)
        if zeroFill { put(1, &reloc, section + (wide ? 64 : 56)) }
        let inspected = try FileTools43MachO.inspect(reloc)
        check(inspected[0].capacity == 192 - (wide ? 32 : 28), "relocation bounds header capacity")
        fails("growth over zero relocation record") {
            _ = try FileTools43MachO.edit(reloc, slice: 0, command: nil, path: "/relocation/table")
        }
        var roomy = reloc
        put(400, &roomy, ro)
        let changed = try FileTools43MachO.edit(roomy, slice: 0, command: nil, path: "/reloc")
        check(changed[400..<408] == roomy[400..<408], "zero relocation preserved")
        roomy[400] = 0x7f
        let nonzero = try FileTools43MachO.edit(roomy, slice: 0, command: nil, path: "/reloc")
        check(nonzero[400..<408] == roomy[400..<408], "nonzero relocation preserved")
        for (offset, count): (UInt32, UInt32) in [(0, 1), (1020, 1), (192, UInt32.max), (UInt32.max, UInt32.max), (UInt32.max, 0), (8, 1)] {
            var corrupt = reloc; put(offset, &corrupt, ro); put(count, &corrupt, rn)
            fails("invalid section relocation bounds") { _ = try FileTools43MachO.inspect(corrupt) }
            checks += 1
        }
    }
}

// Deterministic hostile bytes must throw, never trap.
var seed: UInt64 = 17
for _ in 0..<1000 {
    var bytes = Data()
    for _ in 0..<128 { seed = seed &* 6364136223846793005 &+ 1; bytes.append(UInt8(truncatingIfNeeded: seed >> 32)) }
    _ = try? FileTools43MachO.inspect(bytes)
}
try FileTools43Safety.validateSVG(Data("<svg xmlns=\"http://www.w3.org/2000/svg\"><path d=\"M0 0L1 1\"/></svg>".utf8))
checks += 1
for text in [
    "<!DOCTYPE svg [<!ENTITY e SYSTEM 'file:///etc/passwd'>]><svg>&e;</svg>",
    "<svg><script>alert(1)</script></svg>",
    "<svg><image href='https://example.invalid/a'/></svg>",
    "<svg onload='x'/>", "<html/>",
    "<svg><path style='fill:url(https://example.invalid)'/></svg>",
    "<svg><foreignObject/></svg>", "<svg><style>@import 'x'</style></svg>",
    "<svg><use href='#a'/></svg>", "<svg>"
] { fails("unsafe svg") { try FileTools43Safety.validateSVG(Data(text.utf8)) }; checks += 1 }
let name = FileTools43Safety.exportName("../../../../x/😀", index: 7)
check(!name.contains("/") && !name.contains("..") && name.hasPrefix("7-"), "safe export")
check(FileTools43Safety.exportName("x", index: 1) != FileTools43Safety.exportName("x", index: 2), "unique export")
check(FileTools43PreviewKind.detect("A.SVG") == .svg, "svg routing")
check(FileTools43PreviewKind.detect("a.m3u8") == nil, "no remote playlists")
check(FileTools43PreviewKind.detect("a.mp4") == .video, "video routing")
check(FileTools43PreviewKind.detect("Assets.car") == .catalog, "catalog routing")
check(FileTools43ZipPassword.isValid("", confirmation: nil, required: false), "optional clear zip")
check(!FileTools43ZipPassword.isValid("", confirmation: nil, required: true), "required password")
check(FileTools43ZipPassword.isValid("secret", confirmation: "secret", required: true), "matching password")
check(!FileTools43ZipPassword.isValid("secret", confirmation: "other", required: true), "confirmation mismatch")
check(!FileTools43ZipPassword.isValid("a\0b", confirmation: nil, required: true), "nul password")
check(!FileTools43ZipPassword.isValid(String(repeating: "é", count: 513), confirmation: nil, required: true), "utf8 password cap")
let source = "let café = \"if 12\" // let 99\nlet n = 42"
let spans = FileTools43Syntax.spans(source, extension: "swift")
check(spans.filter { $0.token == .keyword }.count == 2, "keyword excludes comment/string")
check(spans.filter { $0.token == .number }.count == 1, "number excludes comment/string")
check(spans.filter { $0.token == .string }.count == 1, "string")
check(spans.filter { $0.token == .comment }.count == 1, "comment")
check(FileTools43Syntax.spans("print(3) # return 5", extension: "py").filter { $0.token == .comment }.count == 1, "python comments")
check(FileTools43Syntax.spans(String(repeating: "a", count: 256001), extension: "swift").isEmpty, "bounded tokenizer")
print("PASS \(checks) production file-tools runtime checks plus malformed-input corpus")
'''
with tempfile.TemporaryDirectory(prefix="filetools43-") as temporary:
    tmp = Path(temporary)
    main = tmp / "main.swift"
    main.write_text(CHECKS)
    sources = [ROOT / "ios-app/Apps" / f"FileTools43{name}.swift"
               for name in ["MachO", "Safety", "Syntax"]]
    binary = tmp / "checks"
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5",
                    *map(str, sources), str(main), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
