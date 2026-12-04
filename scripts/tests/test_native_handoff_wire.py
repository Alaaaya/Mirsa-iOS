import json, os, pathlib, struct, subprocess, tempfile, unittest
ROOT = pathlib.Path(__file__).resolve().parents[2]
def frame(*fields):
    return b"".join(struct.pack(">I", len(f)) + f for f in fields)
def u(n): return struct.pack(">Q", n)
def request():
    return frame(b"MirsaNativeRefresh/v4/request",u(4),b"a"*32,u(1),b"b"*32,b"c"*32,u(100),u(600),b"d"*32,b"e"*32)
class WireRuntime(unittest.TestCase):
    def test_production_decoder(self):
        raw = request()
        aad = frame(b"MirsaNativeRefresh/v4/aad",raw,b"f"*32,b"DEVICE-1",b"e"*32,b"d"*32)
        envelope = frame(b"MirsaNativeRefresh/v4/envelope",aad,b"n"*12,b"ciphertext",b"t"*16)
        request_cases = [raw[:i] for i in range(len(raw))]
        request_cases += [raw+b"x",b"\xff"*4,raw.replace(b"/v4/",b"/v3/"),b"x"*4097]
        envelope_cases = [envelope[:i] for i in range(len(envelope))]
        envelope_cases += [envelope+b"x",envelope.replace(b"DEVICE-1",b"DEVICE_1"),
                           envelope.replace(b"d"*32,b"z"*32),envelope.replace(b"e"*32,b"z"*32),
                           envelope.replace(b"a"*32,b"z"*32)]
        fixture = {"request":list(raw),"envelope":list(envelope),
                   "badRequests":[list(x) for x in request_cases],
                   "badEnvelopes":[list(x) for x in envelope_cases]}
        main = r'''
import Foundation
typealias W = MirsaNativeHandoffWire
var assertions = 0
func check(_ value: Bool) { assertions += 1; if !value { fatalError("assertion") } }
func rejects(_ operation: () throws -> Void) {
    do { try operation(); fatalError("accepted malformed bytes") }
    catch { assertions += 1 }
}
let f = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [String:Any]
func data(_ key: String) -> Data { Data((f[key] as! [NSNumber]).map { $0.uint8Value }) }
let r = try W.Request(data("request"))
check(r.id == Data(repeating: 97, count: 32))
let e = try W.Envelope(data("envelope"), expected: r)
check(e.device == "DEVICE-1" && e.ciphertext == Data("ciphertext".utf8))
for bytes in f["badRequests"] as! [[NSNumber]] {
    rejects { _ = try W.Request(Data(bytes.map { $0.uint8Value })) }
}
for bytes in f["badEnvelopes"] as! [[NSNumber]] {
    rejects { _ = try W.Envelope(Data(bytes.map { $0.uint8Value }), expected: r) }
}
check(try W.framed([Data("A".utf8), W.integer(1)], limit: 17) == Data([0,0,0,1,65,0,0,0,8,0,0,0,0,0,0,0,1]))
rejects { _ = try W.framed([Data(repeating: 1, count: 5)], limit: 8) }
rejects { _ = try W.framed([], limit: -1) } // handled below by independent bounds guard
try r.checkTime(utc: 100, monotonic: 10, localDeadline: 11)
rejects { try r.checkTime(utc: 600, monotonic: 10, localDeadline: 11) }
rejects { try r.checkTime(utc: 100, monotonic: 11, localDeadline: 11) }
rejects { try r.checkTime(utc: 1, monotonic: 10, localDeadline: 11) }
rejects { try r.checkTime(utc: 100, monotonic: .nan, localDeadline: 11) }
var reader = try W.Reader(Data([0,0,0,0]), limit: 4)
check(try reader.field(0).isEmpty)
try reader.finish()
let prefixed = Data([99,99]) + data("request")
check(try W.Request(prefixed.dropFirst(2)) == r)
print("PASS \(assertions) actual native wire runtime checks")
'''
        with tempfile.TemporaryDirectory() as temp:
            folder = pathlib.Path(temp)
            (folder/"main.swift").write_text(main)
            (folder/"fixture.json").write_text(json.dumps(fixture))
            subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5",str(ROOT/"ios-app/Apps/MirsaNativeHandoffWire.swift"),str(folder/"main.swift"),"-o",str(folder/"wire")],check=True)
            subprocess.run([str(folder/"wire"),str(folder/"fixture.json")],check=True)
if __name__ == "__main__": unittest.main()
