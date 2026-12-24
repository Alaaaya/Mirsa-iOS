
// A Foundation-only localization fixture. The exact production watchdog and
// OTAChunkError definitions above are compiled unchanged, never reimplemented.
private var fixtureArabic = false
func personalText(_ en: String, _ ar: String) -> String { fixtureArabic ? ar : en }

@MainActor private final class WatchdogProbe {
    var logs: [String] = []
    var calls = 0
    var workerCancelled = false
}
@MainActor private final class Suspended<Value> {
    var continuation: CheckedContinuation<Value, Never>?
    var ready: Bool { continuation != nil }
    func wait() async -> Value {
        await withCheckedContinuation { continuation = $0 }
    }
    func release(_ value: Value) {
        let c = continuation
        continuation = nil
        precondition(c != nil)
        c!.resume(returning: value)
    }
}

@main struct Watchdog69RegressionMain {
    @MainActor static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }
    @MainActor static func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while !condition() {
            if ProcessInfo.processInfo.systemUptime > deadline { fatalError("Regression synchronization timeout") }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }
    @MainActor static func main() async throws {
        var passed: [String] = []

        let success = WatchdogProbe()
        let value = try await OTAUploadWatchdog<Int>.run(phase: "success", idleTimeout: 1, tick: 0.005,
            diagnostic: { success.logs.append($0) }) { touch in
                success.calls += 1
                touch()
                return 42
            }
        check(value == 42 && success.calls == 1, "Success value or operation count changed")
        check(success.logs.contains("[mirsa-time] ota upload-success complete"), "Missing success diagnostic")
        let logCount = success.logs.count
        try await Task.sleep(nanoseconds: 30_000_000)
        check(success.logs.count == logCount, "Timer survived successful completion")
        passed.append("success-and-timer-cleanup")

        let expectedURL = URL(string: "https://example.invalid/fixture")!
        let actualURL = try await OTAUploadWatchdog<URL>.run(phase: "url", diagnostic: { _ in }) { _ in expectedURL }
        check(actualURL == expectedURL, "URL generic specialization changed")
        let actualString = try await OTAUploadWatchdog<String>.run(phase: "auth", diagnostic: { _ in }) { _ in "fixture" }
        check(actualString == "fixture", "String generic specialization changed")
        passed.append("url-and-string-generic-results")

        let expectedError = NSError(domain: "FixtureError", code: 731, userInfo: ["fixture": "retained"])
        let errors = WatchdogProbe()
        do {
            let _: Int = try await OTAUploadWatchdog<Int>.run(phase: "error",
                diagnostic: { errors.logs.append($0) }) { _ in throw expectedError }
            fatalError("Operation error was lost")
        } catch {
            let e = error as NSError
            check(e.domain == expectedError.domain && e.code == 731
                  && e.userInfo["fixture"] as? String == "retained", "Error identity/details changed")
            check(errors.logs.contains("[mirsa-time] ota upload-error failed domain=FixtureError code=731"),
                  "Failure diagnostic changed")
        }
        passed.append("operation-error-propagation")

        let server = WatchdogProbe()
        do {
            let _: Int = try await OTAUploadWatchdog<Int>.run(phase: "server",
                diagnostic: { server.logs.append($0) }) { _ in throw OTAChunkError.server(429) }
            fatalError("Server error was lost")
        } catch {
            check((error as? OTAChunkError) == .server(429), "Typed server error changed")
            check(server.logs.contains(where: { $0.hasSuffix(" http-status=429") }), "HTTP status diagnostic lost")
        }
        passed.append("typed-server-error-and-diagnostic")

        let preCancelled = WatchdogProbe()
        let preTask = Task { @MainActor in
            try await OTAUploadWatchdog<Int>.run(phase: "pre-cancel",
                diagnostic: { preCancelled.logs.append($0) }) { _ in preCancelled.calls += 1; return 1 }
        }
        preTask.cancel()
        do { _ = try await preTask.value; fatalError("Pre-cancellation was ignored") }
        catch { check(error is CancellationError, "Pre-cancellation error changed") }
        check(preCancelled.calls == 0 && preCancelled.logs.isEmpty, "Cancelled task started operation")
        passed.append("pre-cancellation-prevents-start")

        let cancel = WatchdogProbe()
        let cancelGate = Suspended<Int>()
        let cancelTask = Task { @MainActor in
            try await OTAUploadWatchdog<Int>.run(phase: "cancel", idleTimeout: 1, tick: 0.005,
                diagnostic: { cancel.logs.append($0) }) { _ in await cancelGate.wait() }
        }
        try await waitUntil { cancelGate.ready }
        cancelTask.cancel()
        do { _ = try await cancelTask.value; fatalError("In-flight cancellation was ignored") }
        catch { check(error is CancellationError, "In-flight cancellation error changed") }
        let cancelLogs = cancel.logs
        cancelGate.release(4)
        try await Task.sleep(nanoseconds: 30_000_000)
        check(cancel.logs == cancelLogs, "Late success resumed or logged after cancellation")
        passed.append("in-flight-cancellation-with-stuck-worker-and-late-success")

        let cooperative = WatchdogProbe()
        let cooperativeTask = Task { @MainActor in
            try await OTAUploadWatchdog<Int>.run(phase: "cooperative", diagnostic: { _ in }) { _ in
                cooperative.calls += 1
                do { try await Task.sleep(nanoseconds: 10_000_000_000); return 0 }
                catch { cooperative.workerCancelled = Task.isCancelled; throw error }
            }
        }
        try await waitUntil { cooperative.calls == 1 }
        cooperativeTask.cancel()
        do { _ = try await cooperativeTask.value; fatalError("Cooperative cancellation was ignored") }
        catch { check(error is CancellationError, "Cooperative error changed") }
        try await waitUntil { cooperative.workerCancelled }
        passed.append("cancellation-cancels-worker")

        for arabic in [false, true] {
            fixtureArabic = arabic
            let timeout = WatchdogProbe()
            let timeoutGate = Suspended<Int>()
            let timeoutTask = Task { @MainActor in
                try await OTAUploadWatchdog<Int>.run(phase: "timeout", idleTimeout: 0.08, tick: 0.005,
                    diagnostic: { timeout.logs.append($0) }) { _ in await timeoutGate.wait() }
            }
            try await waitUntil { timeoutGate.ready }
            do { _ = try await timeoutTask.value; fatalError("Idle timeout was ignored") }
            catch {
                let e = error as NSError
                let message = personalText("Upload stalled during timeout. No progress for 45 seconds. Try again.",
                    "توقف الرفع بمرحلة timeout. ما صار تقدم خلال 45 ثانية. جرب مرة تانية.")
                check(e.domain == NSURLErrorDomain && e.code == URLError.timedOut.rawValue,
                      "Timeout domain/code changed")
                check(e.localizedDescription == message, "Timeout localization call changed")
            }
            check(timeout.logs.filter { $0.contains(" timeout domain=") }.count == 1, "Timeout not exactly once")
            let timeoutLogs = timeout.logs
            timeoutGate.release(7)
            try await Task.sleep(nanoseconds: 30_000_000)
            check(timeout.logs == timeoutLogs, "Late result resumed or logged after timeout")
            passed.append(arabic ? "timeout-ar-and-late-result" : "timeout-en-and-late-result")
        }

        let activity = WatchdogProbe()
        let activityGate = Suspended<Int>()
        let activityTask = Task { @MainActor in
            try await OTAUploadWatchdog<Int>.run(phase: "activity", idleTimeout: 1, tick: 0.01,
                diagnostic: { activity.logs.append($0) }) { touch in
                for _ in 0..<13 {
                    touch()
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                return await activityGate.wait()
            }
        }
        try await waitUntil { activityGate.ready }
        activityGate.release(19)
        let activityValue = try await activityTask.value
        check(activityValue == 19 && !activity.logs.contains(where: { $0.contains(" timeout domain=") }),
              "Activity did not reset idle deadline")
        passed.append("activity-resets-idle-deadline")

        for _ in 0..<20 {
            let gate = Suspended<Int>()
            let task = Task { @MainActor in
                try await OTAUploadWatchdog<Int>.run(phase: "race", diagnostic: { _ in }) { _ in await gate.wait() }
            }
            try await waitUntil { gate.ready }
            task.cancel()
            gate.release(23)
            do { let result = try await task.value; check(result == 23, "Race corrupted value") }
            catch { check(error is CancellationError, "Race corrupted error") }
        }
        // Drain all late worker/cancellation tasks, a double-resume would trap.
        try await Task.sleep(nanoseconds: 30_000_000)
        passed.append("twenty-cancel-completion-races-no-double-resume")

        let receipt: [String: Any] = ["status": "PASS", "testCount": passed.count, "tests": passed,
            "raceIterations": 20, "scope": "exact production OTAUploadWatchdog and OTAChunkError; localization fixture only"]
        let data = try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: "build/precommit/watchdog-runtime.json"))
        print(String(data: data, encoding: .utf8)!)
    }
}
