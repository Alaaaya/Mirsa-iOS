import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}
let payload = #"{"procName":"Example","bundleID":"com.example.app","faultingThread":0,"usedImages":[{"name":"Example"},{"name":"Chosen.dylib"},{"name":"Unused.dylib"}],"threads":[{"triggered":true,"frames":[{"imageIndex":0,"symbol":"main"},{"imageIndex":1,"symbol":"hook"}]},{"frames":[{"imageIndex":2}]}]}"#
let report = try MirsaCrashParser.parse(Data(payload.utf8))
let matches = MirsaCrashAttribution.matchingFrames(in: report, injectedImages: ["/private/Chosen.dylib", "Unused.dylib"])
expect(matches.count == 1 && matches.first?.image == "Chosen.dylib", "Only injected frames in the faulting thread match")
expect(MirsaCrashAttribution.matchingFrames(in: report, injectedImages: ["chosen.dylib"]).isEmpty, "Case-sensitive image identity")
expect(MirsaCrashAttribution.matchingFrames(in: report, injectedImages: []).isEmpty, "Unknown images are not attributed")
var unknown = report; unknown.crashedThread = nil
expect(MirsaCrashAttribution.matchingFrames(in: unknown, injectedImages: ["Chosen.dylib"]).isEmpty, "Unknown crashing thread is not guessed")
for name in ["Report.ips", "App-2026.crash", "Upper.IPS"] { expect(MirsaCrashAttribution.validReportName(name), "Valid report") }
for name in ["", ".", "..", "../r.ips", "a/b.ips", "a\\b.ips", "a\0.ips", "r.txt", String(repeating: "a", count: 252) + ".ips"] {
    expect(!MirsaCrashAttribution.validReportName(name), "Reject unsafe or oversized report name")
}
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let store = MirsaTelemetryStore(url: root)
_ = try store.importCrash(Data(payload.utf8), provenance: .pairedDevice)
expect(store.crashes(for: "com.example.app").count == 1, "Exact app identity")
expect(store.crashes(for: "com.example.other").isEmpty, "No cross-app report assignment")
expect(store.crashes(for: "com.example.app").first?.provenance == .pairedDevice, "Paired provenance")
print("Crash attribution fixtures passed")
