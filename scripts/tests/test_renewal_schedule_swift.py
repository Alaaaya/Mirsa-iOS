#!/usr/bin/env python3
"""Compile and exercise the production scheduling method with platform mocks."""
from pathlib import Path
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
source = (ROOT / "ios-app/Apps/AppsStore.swift").read_text()
method = "    func scheduleBackgroundRefresh()" + source.split(
    "    func scheduleBackgroundRefresh()", 1
)[1].split('\n}\n\n@_silgen_name', 1)[0]
harness = r"""
import Foundation
enum AppState { case active, background }
final class UIApplication {
    static let shared = UIApplication()
    var applicationState = AppState.active
}
final class GitHubWatcher {
    static let shared = GitHubWatcher()
    var sources: [String] = []
}
final class BGAppRefreshTaskRequest {
    let identifier: String
    var earliestBeginDate: Date?
    init(identifier: String) { self.identifier = identifier }
}
final class BGTaskScheduler {
    static let shared = BGTaskScheduler()
    var submitted: BGAppRefreshTaskRequest?
    var cancelled = 0
    func cancel(taskRequestWithIdentifier: String) { cancelled += 1 }
    func submit(_ request: BGAppRefreshTaskRequest) throws { submitted = request }
}
enum Failure: LocalizedError {
    case blocked
    var errorDescription: String? { "protected prerequisites" }
}
final class Store {
    static let bgTaskID = "mock.renewal"
    var error: String?
    var autoRefresh = false
    var realApps = [1]
    var nextRenewal: Date? = nil
    var failPreflight = true
    var checks = 0
    var reminders = 0
    func preflightRenewalLibrary(background: Bool) throws {
        precondition(!background)
        checks += 1
        if failPreflight { throw Failure.blocked }
    }
    func preflightRenewal(_ app: Int, background: Bool) throws {
        precondition(!background)
        checks += 1
    }
    func scheduleExpiryReminders() { reminders += 1 }
"""
tests = r"""
}
@main struct Run {
    static func main() {
        let store = Store()
        store.scheduleBackgroundRefresh()
        precondition(store.error?.contains("protected prerequisites") == true)
        precondition(store.reminders == 1 && store.checks == 1)
        precondition(BGTaskScheduler.shared.submitted == nil)
        store.error = nil
        store.failPreflight = false
        store.autoRefresh = true
        store.scheduleBackgroundRefresh()
        precondition(store.error == nil && store.reminders == 2 && store.checks == 3)
        precondition(BGTaskScheduler.shared.submitted?.identifier == Store.bgTaskID)
        precondition(BGTaskScheduler.shared.cancelled == 1)
        UIApplication.shared.applicationState = .background
        store.failPreflight = true
        store.scheduleBackgroundRefresh()
        precondition(store.error == nil && store.checks == 3 && store.reminders == 3)
        print("PASS actual scheduler foreground error reporting, valid scheduling and background preflight suppression")
        print("LIMIT platform mocks, no OS background scheduling or device evidence")
    }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / "Schedule.swift"
    path.write_text(harness + method + tests)
    exe = str(Path(tmp) / "schedule")
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5",
                    "-parse-as-library", str(path), "-o", exe], check=True)
    subprocess.run([exe], check=True)
