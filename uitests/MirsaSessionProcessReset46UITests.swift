#if DEBUG && MIRSA_SESSION_PROCESS_TESTS
import XCTest

/// Runs on a fresh disposable simulator only. Uses no Apple account and no real session material.
final class MirsaSessionProcessReset46UITests: XCTestCase {
    @MainActor
    func testCheckedKeychainRestoreAcrossTerminatedAppProcesses() throws {
        continueAfterFailure = false
        let run = UUID().uuidString
        let app = XCUIApplication()
        app.launchArguments = ["-MirsaSessionProcessReset46"]
        app.launchEnvironment = ["MIRSA_SESSION_RESET_RUN": run, "MIRSA_SESSION_RESET_PHASE": "seed"]
        app.launch()
        app.activate()
        let resultA = app.staticTexts["sessionReset.result"]
        XCTAssertTrue(resultA.waitForExistence(timeout: 15))
        let seeded = NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "SEEDED", "FAIL:")
        expectation(for: seeded, evaluatedWith: resultA)
        waitForExpectations(timeout: 15)
        XCTAssertEqual(resultA.label, "SEEDED")
        let processA = app.staticTexts["sessionReset.process"].label
        let identityA = app.staticTexts["sessionReset.identity"].label
        XCTAssertFalse(identityA.isEmpty)
        XCTAssertEqual(app.staticTexts["sessionReset.counters"].label,
                       "operations=0;validations=0;commits=0;discards=0")
        app.terminate()
        XCTAssertEqual(app.state, .notRunning)
        // No reinstall, no Keychain rewrite, no fixture-state serialization by test runner.
        app.launchEnvironment["MIRSA_SESSION_RESET_PHASE"] = "restore"
        app.launch()
        app.activate()
        let resultB = app.staticTexts["sessionReset.result"]
        XCTAssertTrue(resultB.waitForExistence(timeout: 15))
        let restored = NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "RESTORED_LOCAL_FIXTURE", "FAIL:")
        expectation(for: restored, evaluatedWith: resultB)
        waitForExpectations(timeout: 15)
        XCTAssertEqual(resultB.label, "RESTORED_LOCAL_FIXTURE")
        let processB = app.staticTexts["sessionReset.process"].label
        XCTAssertNotEqual(processB, processA)
        XCTAssertNotEqual(processB.split(separator: "|").first, processA.split(separator: "|").first,
                          "The operating-system PID must change, not merely receiver identity")
        XCTAssertEqual(app.staticTexts["sessionReset.identity"].label, identityA)
        XCTAssertEqual(app.staticTexts["sessionReset.counters"].label,
                       "operations=1;validations=1;commits=1;discards=0")
        app.terminate()
    }
}
#endif
