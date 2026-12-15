#!/usr/bin/env python3
"""Compile and exercise production methods with instrumented platform boundaries.
Not an iOS SDK build. No network or device access.
"""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "ios-app/Apps/AppsExtras.swift").read_text()
def method(signature):
    start = source.index(signature)
    brace = source.index("{", start)
    depth = 1
    end = brace + 1
    while depth:
        if source[end] == "{": depth += 1
        if source[end] == "}": depth -= 1
        end += 1
    return source[start:end]

source_struct = source[source.index("struct GitHubSource:"):source.index("@MainActor\nfinal class GitHubWatcher")]
harness = r"""
import Foundation
enum AppLocation { case container, real }
struct App { let id: String; let location: AppLocation }
struct Pending { let bundleID: String }
struct AppViewModel { static let shared = Self() }
struct InstallTracker {
    static let shared = Self()
    enum Phase { case preparing, installing }
    func begin(key: String, cancel: () -> Void) -> Int { 1 }
    static func urlKey(_ url: URL) -> String { url.absoluteString }
    func end(_ token: Int) {}
    func set(_ token: Int, phase: Phase) {}
}
func tr(_ en: String, _ ar: String) -> String { en }
enum MirsaTr { static func p(_ s: String, _ n: Int) -> String { String(n) } }
@MainActor final class AppsStore {
    static let shared = AppsStore()
    static var isSetupMode = false
    var apps: [App] = []
    var pending: Pending?
    var downloadTask: Int?
    var busy: String?
    var error: String?
    var installToken: Int?
    var downloads = 0, imports = 0, commits = 0
    var commitLocation: AppLocation?
    var failDownload = false
    var failCommit = false
    var conflictChoice = false
    func cancelDownload() {}
    func downloadIPA(from: URL, message: String, appID: String?) async throws -> URL {
        downloads += 1
        if failDownload { throw CancellationError() }
        return URL(fileURLWithPath: "/tmp/mirsa-fixture-does-not-exist")
    }
    func importIPA(from: URL) async { imports += 1; pending = Pending(bundleID: "guest") }
    // Faithful AppsStore.commitPending conflict boundary: false with nil error
    // and retained pending is a choice, not a successful installation.
    func commitPending(to: AppLocation, vm: AppViewModel) async -> Bool {
        commits += 1; commitLocation = to
        if to == .container, let p = pending,
           apps.contains(where: { $0.id == p.bundleID && $0.location == .container }) {
            conflictChoice = true
            return false
        }
        if failCommit { return false }
        pending = nil
        return true
    }
    func scheduleExpiryReminders() {}
    func reset() {
        apps = []; pending = nil; downloads = 0; imports = 0; commits = 0
        error = nil; failDownload = false; failCommit = false; conflictChoice = false
    }
    MANUAL
}
SOURCE_STRUCT
@MainActor final class Watcher {
    struct Release {
        struct Asset { let name: String; let browser_download_url: URL }
        let tag_name: String
        let assets: [Asset]
    }
    var checking = false
    var lastResult: String?
    var sources: [GitHubSource] = []
    func latest(_ repo: String) async throws -> Release {
        await Task.yield()
        return Release(tag_name: "v2", assets: [.init(name: "Guest.ipa", browser_download_url: URL(string: "https://example.invalid/Guest.ipa")!)])
    }
    GH
}
@MainActor enum Probe {
    static var hold = false
    static var feedCalls = 0, buildCalls = 0, active = 0, peak = 0
    static var outcome = "new"
    static func reset(_ value: String) {
        hold = true; feedCalls = 0; buildCalls = 0; active = 0; peak = 0; outcome = value
    }
}
enum MirsaUITestHarness { static let active = false }
@MainActor enum MirsaSourceFeed {
    struct Feed { let root: [String: Any] }
    static func fetch() async throws -> Feed {
        Probe.feedCalls += 1
        while Probe.hold { await Task.yield() }
        if Probe.outcome == "error" { throw CancellationError() }
        var entry: [String: Any] = ["version": "2", "buildVersion": "2", "downloadURL": "https://example.invalid/Mirsa.ipa"]
        if Probe.outcome == "current" { entry["buildVersion"] = "1" }
        if Probe.outcome == "olderVersion" { entry["version"] = "0" }
        if Probe.outcome == "tagOnly" { entry.removeValue(forKey: "buildVersion"); entry["tag_name"] = "999" }
        if Probe.outcome == "invalidBuild" { entry["buildVersion"] = "v999" }
        if Probe.outcome == "badURL" { entry["downloadURL"] = "http://example.invalid/Mirsa.ipa" }
        return Feed(root: ["apps": [["bundleIdentifier": Probe.outcome == "wrongApp" ? "com.other" : "com.alaa.mirsa", "versions": [entry]]]])
    }
}
struct Manifest {
    let build: String
    let version: String
    let ipa_url = URL(string: "https://example.invalid/Mirsa.ipa")!
    let sha256 = String(repeating: "a", count: 64)
    let notes: [String: String]? = nil
}
@MainActor enum MirsaUpdateSource {
    static var configuredURL: URL?
    static func fetch() async -> Manifest? {
        Probe.feedCalls += 1
        while Probe.hold { await Task.yield() }
        if Probe.outcome == "error" { return nil }
        return Manifest(build: Probe.outcome == "current" ? "1" : "2", version: "2")
    }
    static func expect(_ digest: String, for url: URL) {}
}
@MainActor final class Updater {
    struct Release {
        struct Asset { let name: String; let browser_download_url: URL }
        let tag_name: String; let name: String?; let body: String?; let assets: [Asset]
    }
    var available: Release?
    var installing = false
    var checking = false
    private var checkInFlight = false
    var snoozedUntil: Date?
    static let currentBuild = "1"
    static let currentVersion = "1"
    // These boundaries are traps/counters: discovery must never touch payloads or GitHub tags.
    func latestRelease() async -> Release? { fatalError("tag lookup reached") }
    func actualBuild(_ rel: Release) async -> String? { Probe.buildCalls += 1; fatalError("payload reached") }
    func updaterDownload(_ url: URL) async throws -> URL { fatalError("payload reached") }
    static func verifiedUpdate(_ url: URL) async throws { fatalError("payload reached") }
    CHECK
}
@main struct Tests {
    @MainActor static func main() async throws {
        let store = AppsStore.shared
        // Legacy persisted sources decode with the new optional discovery fields absent.
        let legacy = try JSONDecoder().decode(GitHubSource.self, from: Data(#"{"repo":"a/b"}"#.utf8))
        precondition(legacy.availableTag == nil)
        for install in [false, true] {
            for source in [
                GitHubSource(repo: "first"),
                GitHubSource(repo: "tagOnly", lastTag: "v1"),
                GitHubSource(repo: "removed", lastTag: "v1", appID: "removed")
            ] {
                store.reset()
                // A matching guessed bundle is not a persisted source mapping.
                store.apps = [App(id: "guest", location: .real)]
                let watcher = Watcher(); watcher.sources = [source]
                let found = await watcher.checkAll(install: install)
                precondition(found == 1)
                precondition(store.downloads == 0 && store.imports == 0 && store.pending == nil)
                precondition(watcher.sources[0].appID == source.appID)
                precondition(watcher.sources[0].lastTag == source.lastTag)
                precondition(watcher.sources[0].availableTag == "v2")
                precondition(watcher.sources[0].availableAssetURL != nil)
            }
        }
        for location in [AppLocation.container, .real] {
            store.reset(); store.apps = [App(id: "guest", location: location)]
            let watcher = Watcher()
            watcher.sources = [GitHubSource(repo: "approved", appID: "guest")]
            _ = await watcher.checkAll(install: true)
            if location == .container {
                precondition(store.downloads == 0 && store.imports == 0 && store.commits == 0)
                precondition(store.pending == nil && !store.conflictChoice)
                precondition(watcher.sources[0].lastTag == nil && watcher.sources[0].availableTag == "v2")
            } else {
                precondition(store.downloads == 1 && store.imports == 1 && store.commits == 1)
                precondition(store.commitLocation == location && store.pending == nil)
                precondition(watcher.sources[0].lastTag == "v2" && watcher.sources[0].availableTag == nil)
            }
        }
        store.reset(); store.apps = [App(id: "guest", location: .real)]; store.failDownload = true
        let failed = Watcher(); failed.sources = [GitHubSource(repo: "approved", lastTag: "v1", appID: "guest")]
        _ = await failed.checkAll(install: true)
        precondition(failed.sources[0].lastTag == "v1" && failed.sources[0].availableTag == "v2")
        store.reset()
        let manual = await store.installFromURL(URL(string: "https://example.invalid/manual.ipa")!)
        precondition(!manual && store.downloads == 1 && store.imports == 1 && store.pending != nil && store.commits == 0)
        store.reset()
        _ = await store.installFromURL(URL(string: "https://example.invalid/manual.ipa")!, location: .container)
        precondition(store.commits == 1 && store.pending == nil)
        // Manual replacement still opens the real conflict flow without reporting success.
        store.reset(); store.apps = [App(id: "guest", location: .container)]
        let conflict = await store.installFromURL(URL(string: "https://example.invalid/manual.ipa")!)
        precondition(!conflict && store.error == nil && store.pending != nil && store.conflictChoice)
        // A false commit with nil error must never advance the source installation tag.
        store.reset(); store.apps = [App(id: "guest", location: .real)]; store.failCommit = true
        let rejected = Watcher()
        rejected.sources = [GitHubSource(repo: "approved", lastTag: "v1", appID: "guest")]
        _ = await rejected.checkAll(install: true)
        precondition(store.error == nil && store.pending != nil)
        precondition(rejected.sources[0].lastTag == "v1" && rejected.sources[0].availableTag == "v2")
        // A user's prepared import must survive unattended discovery unchanged.
        for location in [AppLocation.container, .real] {
            store.reset(); store.apps = [App(id: "guest", location: location)]
            store.pending = Pending(bundleID: "user-prepared")
            let blocked = Watcher(); blocked.sources = [GitHubSource(repo: "approved", appID: "guest")]
            _ = await blocked.checkAll(install: true)
            precondition(store.downloads == 0 && store.imports == 0 && store.commits == 0)
            precondition(store.pending?.bundleID == "user-prepared")
            precondition(blocked.sources[0].lastTag == nil && blocked.sources[0].availableTag == "v2")
        }
        print("PASS production GitHub discovery, metadata-only containers, preserved real updates, pending protection, false commits and manual choice")
        for manifest in [false, true] {
          MirsaUpdateSource.configuredURL = manifest ? URL(string: "https://example.invalid/manifest.json") : nil
          for outcome in (manifest ? ["new", "current", "error", "cancel"] : ["new", "current", "error", "olderVersion", "tagOnly", "invalidBuild", "badURL", "wrongApp", "cancel"]) {
            Probe.reset(outcome)
            let updater = Updater()
            updater.checking = true
            let first = Task { @MainActor in await updater.check() }
            while Probe.feedCalls == 0 { await Task.yield() }
            let followers = (0..<100).map { _ in Task { @MainActor in await updater.check(force: true) } }
            for follower in followers { await follower.value }
            if outcome == "cancel" { first.cancel() }
            Probe.hold = false
            await first.value
            precondition(Probe.feedCalls == 1 && Probe.buildCalls == 0)
            precondition((updater.available != nil) == (outcome == "new"))
            precondition(Probe.active == 0 && updater.checking)
            updater.available = nil
            await updater.check(force: true)
            precondition(Probe.feedCalls == 2 && Probe.buildCalls == 0)
          }
        }
        MirsaUpdateSource.configuredURL = nil
        // Pre-network early returns also release ownership.
        let updater = Updater()
        AppsStore.isSetupMode = true; await updater.check()
        AppsStore.isSetupMode = false; updater.installing = true; await updater.check()
        updater.installing = false; updater.snoozedUntil = Date().addingTimeInterval(60)
        await updater.check()
        Probe.reset("new"); Probe.hold = false
        await updater.check(force: true)
        precondition(Probe.buildCalls == 0 && updater.available != nil)
        print("PASS metadata-only updater: zero payload paths, manifest/feed new/current/error/cancel, invalid/tag-only rejected, 100 reentrant checks coalesced, guards released")
    }
}
"""
harness = harness.replace("SOURCE_STRUCT", source_struct)
harness = harness.replace("MANUAL", method("    func installFromURL("))
harness = harness.replace("GH", method("    func checkAll("))
harness = harness.replace("CHECK", method("    func check(force:"))
compiler = os.environ.get("SWIFTC", "/home/kit/swift62-mirsa-qa/usr/bin/swiftc")
with tempfile.TemporaryDirectory(prefix="mirsa-unattended55-") as directory:
    path = Path(directory)
    (path / "Harness.swift").write_text(harness)
    subprocess.run([compiler, "-parse", str(root / "ios-app/Apps/AppsExtras.swift")], check=True)
    subprocess.run([compiler, "-swift-version", "5", "-parse-as-library",
                    str(path / "Harness.swift"), str(root / "ios-app/Apps/UpdaterMetadata.swift"), "-o", str(path / "tests")], check=True)
    subprocess.run([str(path / "tests")], check=True)
