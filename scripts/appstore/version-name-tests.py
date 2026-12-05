#!/usr/bin/env python3
"""Execute the actual UI name-loading coordinator with deterministic offline fixtures."""
from pathlib import Path
import re, subprocess, tempfile
r=Path(__file__).resolve().parents[2]
s=(r/'ios-app/Apps/AppStoreAccountView.swift').read_text()
f=s[s.index('    private func requestMetadata('):s.index('    private func recordOwnershipFailure(')].replace('private func','func')
# The view is a struct; this harness is a class, so closures need explicit self.
f=f.replace('group.addTask { try await client.versionMetadata(','group.addTask { try await self.client.versionMetadata(')
assert 'self.client.versionMetadata(' in f
policy=(r/'ios-app/AppStore/StoreMetadataRetryPolicy.swift').read_text().replace('import Foundation\n','')
# Real retry policy (maxAttempts, reset). Only the wall-clock back-off is shortened.
policy=re.sub(r'static func delay\(attempt: Int\) -> TimeInterval \{[^}]*\}', 'static func delay(attempt: Int) -> TimeInterval { 0.001 }', policy)
assert '0.001' in policy
# Real on-disk name cache, isolated in a throwaway defaults suite so runs stay hermetic.
cache=(r/'ios-app/AppStore/StoreVersionNameCache.swift').read_text().replace('import Foundation\n','').replace('UserDefaults.standard','testDefaults')
stubs='''import Foundation
let testDefaults = UserDefaults(suiteName: "mirsa-vname-test-" + UUID().uuidString)!
enum MirsaStoreError: Error { case serviceUnavailable }
struct MirsaStoreApp { let bundleID: String }
enum MirsaStoreServerClient {
    struct VersionMetadata { let externalVersionID: String; let status: String; let version: String? }
}
@MainActor final class Client {
    var calls = 0
    var mode = "success"
    func versionMetadata(_ app: MirsaStoreApp, externalVersionIDs ids: [String]) async throws -> [MirsaStoreServerClient.VersionMetadata] {
        calls += 1
        if mode == "timeout" { throw URLError(.timedOut) }
        if mode == "error" { throw URLError(.badServerResponse) }
        if mode == "cancel" { try await Task.sleep(nanoseconds: 5_000_000_000) }
        await Task.yield()
        return ids.map { .init(externalVersionID: $0, status: "ready", version: "2.9.9") }
    }
}
@MainActor final class Harness {
    let client = Client()
    var metadata: [String: [String: MirsaStoreServerClient.VersionMetadata]] = [:]
    var metadataTasks: [String: Task<Void, Never>] = [:]
    var operationGeneration = UUID()
    var metadataAttempts: [String: Int] = [:]
'''
tests='''
@main struct Tests {
    @MainActor static func main() async {
        let app = MirsaStoreApp(bundleID: "example.owned")
        for mode in ["success", "timeout", "error"] {
            let h = Harness(); h.client.mode = mode
            h.requestMetadata(app, ids: (1...20).map(String.init))
            await h.metadataTasks[app.bundleID]?.value
            // Two-item chunks publish progressively; a transport failure is retried up to
            // StoreMetadataRetryPolicy.maxAttempts per chunk, then shown as unavailable.
            var expected = mode == "success" ? 10 : 10 * StoreMetadataRetryPolicy.maxAttempts
            while h.metadata[app.bundleID]?.count != 20 { await h.metadataTasks[app.bundleID]?.value; await Task.yield() }
            precondition(h.client.calls == expected, "calls \\(h.client.calls) != \\(expected)")
            precondition(h.metadata[app.bundleID]?.count == 20)
            precondition(h.metadata[app.bundleID]?.values.allSatisfy { $0.status == (mode == "success" ? "ready" : "unavailable") } == true)
            h.requestMetadata(app, ids: (1...20).map(String.init))
            await h.metadataTasks[app.bundleID]?.value
            precondition(h.client.calls == expected, "known names/errors should not be repeatedly requested")
            if mode == "success" {
                // Names persist: a fresh screen reads them from disk without a request.
                let fresh = Harness(); fresh.requestMetadata(app, ids: (1...20).map(String.init))
                precondition(fresh.client.calls == 0 && fresh.metadata[app.bundleID]?.count == 20)
                testDefaults.removeObject(forKey: "mirsa.store.vnames." + app.bundleID)
            } else {
                // Reopen (reset) gives exhausted rows one new bounded cycle.
                h.requestMetadata(app, ids: ["1", "2"], reset: true)
                while h.metadata[app.bundleID]?["1"] == nil || h.metadata[app.bundleID]?["2"] == nil { await h.metadataTasks[app.bundleID]?.value; await Task.yield() }
                expected += StoreMetadataRetryPolicy.maxAttempts
                precondition(h.client.calls == expected, "reset must allow exactly one more bounded cycle")
            }
        }
        let h = Harness(); h.client.mode = "cancel"
        h.requestMetadata(app, ids: ["885245059", "883790661"])
        while h.client.calls == 0 { await Task.yield() }
        h.operationGeneration = UUID(); h.metadataTasks[app.bundleID]?.cancel()
        await h.metadataTasks[app.bundleID]?.value
        precondition(h.metadata.isEmpty, "cancelled stale lookup must not publish")
        print("PASS actual version-name loader: progressive two-item batches, bounded transport retries, cached ready/failure states, bounded request count, error/timeout ID fallback and cancellation")
    }
}
'''
with tempfile.TemporaryDirectory(prefix='version-name-tests-') as d:
    p=Path(d)/'main.swift';p.write_text(stubs+f+'\n}\n'+policy+'\n'+cache+'\n'+tests)
    subprocess.run(['swiftc','-swift-version','5','-parse-as-library',str(p),'-o',str(Path(d)/'tests')],check=True)
    subprocess.run([str(Path(d)/'tests')],check=True,timeout=30)
