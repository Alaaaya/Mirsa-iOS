#!/usr/bin/env python3
"""Run production fallback watchdog and source gates; no endpoints or credentials."""
from pathlib import Path
import os,subprocess,tempfile
root=Path(__file__).resolve().parents[1]
ota=(root/'ios-app/Apps/CertificateOTA.swift').read_text()
server=(root/'ios-app/Apps/LocalOTAServer.swift').read_text()
helper=ota[ota.index('@MainActor final class OTAUploadWatchdog'):ota.index('final class OTANoRedirect')]
source = """import Foundation
func personalText(_ en: String, _ ar: String) -> String { en }
enum OTAChunkError: Error { case server(Int) }
""" + helper + """
@main struct Check {
@MainActor static func main() async throws {
    var logs=[String]()
    let log: (String)->Void = { logs.append($0) }
    let value=try await OTAUploadWatchdog<Int>.run(phase:"success", diagnostic:log) { _ in 7 }
    precondition(value == 7 && logs.last!.contains("complete"))
    do {
        let _:Int=try await OTAUploadWatchdog<Int>.run(phase:"http", diagnostic:log) { _ in throw OTAChunkError.server(503) }
        fatalError("accepted HTTP failure")
    } catch { precondition(logs.last!.contains("http-status=503")) }
    // A cancellation-ignoring dependency must not trap the timeout in a task group.
    var blocked: CheckedContinuation<Int,Never>?
    let started=ProcessInfo.processInfo.systemUptime
    do {
        let _:Int=try await OTAUploadWatchdog<Int>.run(phase:"stalled", idleTimeout:0.04, tick:0.01, diagnostic:log) { _ in
            await withCheckedContinuation { blocked=$0 }
        }
        fatalError("stalled phase succeeded")
    } catch {
        precondition((error as NSError).code == URLError.timedOut.rawValue)
        precondition(ProcessInfo.processInfo.systemUptime-started < 1)
        precondition(logs.last!.contains("timeout"))
    }
    blocked?.resume(returning:0)
    let progress=try await OTAUploadWatchdog<Int>.run(phase:"progress", idleTimeout:0.06, tick:0.01, diagnostic:log) { touch in
        for _ in 0..<8 { try await Task.sleep(nanoseconds:20_000_000);touch() }
        return 9
    }
    precondition(progress == 9)
    let cancelled=Task { @MainActor in
        try await OTAUploadWatchdog<Int>.run(phase:"cancel", diagnostic:log) { _ in
            try await Task.sleep(nanoseconds:10_000_000_000);return 1
        }
    }
    try await Task.sleep(nanoseconds:10_000_000);cancelled.cancel()
    do { _=try await cancelled.value;fatalError("cancellation ignored") } catch is CancellationError {} catch { fatalError("wrong cancellation") }
    print("PASS production watchdog success, HTTP error, hard idle timeout despite uncooperative child, progress resets, cancellation")
}
}
"""
with tempfile.TemporaryDirectory() as tmp:
 p=Path(tmp);(p/'main.swift').write_text(source)
 subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5','-parse-as-library',str(p/'main.swift'),'-o',str(p/'check')],check=True)
 subprocess.run([str(p/'check')],check=True,timeout=10)
assert 'try? await s.data(for: req)' not in server
for expected in ['http-status=','manifest-validation=passed','manifest-validation=failed','network-error domain=','e.code']:
 assert expected in server,expected
assert 'LocalOTAManifest.preflight(manifest, port: port) { detail in' in ota
assert ota.count('OTAUploadWatchdog<String>.run(phase: "auth"')==2
assert ota.count('OTAUploadWatchdog<URL>.run(phase: "oracle"')==2
assert ota.count('OTAUploadWatchdog<URL>.run(phase: "legacy"')==2
print('PASS both fallback entrypoints bounded and preflight details wired without signed URL logging')
