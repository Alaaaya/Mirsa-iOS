#if DEBUG && MIRSA_SESSION_PROCESS_TESTS && targetEnvironment(simulator)
import SwiftUI
import UIKit
import Darwin

/// CI simulator only. Hook before ANY normal application initialization.
/// No shared account, network, password login, signing or certificate entry point is reachable.
@MainActor
enum MirsaSessionProcessReset46Harness {
    static func runFixtureApp() {
        NSLog("[SessionReset46] entry")
        UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil,
                          NSStringFromClass(MirsaSessionProcessReset46AppDelegate.self))
    }
    static func run() async { await model.run() }
    fileprivate static let model = MirsaSessionProcessReset46Model()
    static var runID: UUID? { UUID(uuidString: ProcessInfo.processInfo.environment["MIRSA_SESSION_RESET_RUN"] ?? "") }
    static var active: Bool {
        ProcessInfo.processInfo.arguments.contains("-MirsaSessionProcessReset46") && runID != nil &&
        ["seed", "restore"].contains(ProcessInfo.processInfo.environment["MIRSA_SESSION_RESET_PHASE"] ?? "")
    }
}

// The disposable test build deliberately uses the application-delegate lifecycle.
// The terminal xcresult showed a live process and no window, and only the entry
// marker: scene connection never occurred. Own the window at didFinishLaunching
// instead of depending on a scene configuration inherited from the SwiftUI app.
@objc(MirsaSessionProcessReset46AppDelegate)
@MainActor
private final class MirsaSessionProcessReset46AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        NSLog("[SessionReset46] did-finish-launching")
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: MirsaSessionProcessReset46View())
        self.window = window
        window.makeKeyAndVisible()
        NSLog("[SessionReset46] window-visible")
        // Backstop: if a system prompt blocks activation, run() still starts (its
        // bounded active wait, then a fixed-stage FAIL) instead of leaving WAIT.
        // run() is single-shot, so didBecomeActive cannot execute it twice.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            Task { await MirsaSessionProcessReset46Harness.run() }
        }
        return true
    }
    func applicationDidBecomeActive(_ application: UIApplication) {
        NSLog("[SessionReset46] application-active")
        Task { await MirsaSessionProcessReset46Harness.run() }
    }
}

private struct MirsaSessionProcessReset46View: View {
    @ObservedObject private var model = MirsaSessionProcessReset46Harness.model
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("SESSION / PROCESS RESET").font(.caption.monospaced()).foregroundStyle(.orange)
            Text(model.result).font(.title3.monospaced()).accessibilityIdentifier("sessionReset.result")
            Text(model.process).font(.caption.monospaced()).accessibilityIdentifier("sessionReset.process")
            Text(model.identitySummary).font(.caption.monospaced()).accessibilityIdentifier("sessionReset.identity")
            Text(model.counters).font(.caption.monospaced()).accessibilityIdentifier("sessionReset.counters")
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.black).foregroundStyle(.white)
    }
}

@MainActor
fileprivate final class MirsaSessionProcessReset46Model: ObservableObject {
    @Published var result = "WAIT"
    @Published var process = ""
    @Published var identitySummary = ""
    @Published var counters = ""
    private let processNonce = UUID().uuidString
    private var ran = false
    private var receiver: MirsaTokenHandoff?
    private var bridge: LocalFixtureBridge?

    private final class NoFiles: MirsaTokenHandoffFileStore {
        func read(_ name: String, limit: Int) throws -> Data? { throw MirsaTokenHandoffWire.Failure.invalid }
        func writeRequest(_ data: Data) throws { throw MirsaTokenHandoffWire.Failure.invalid }
        func removeInbox(ifUnchanged expected: Data) throws { throw MirsaTokenHandoffWire.Failure.invalid }
    }
    /// Local bounded validator. It authenticates NO Apple account and accepts only this run's public fixture.
    private final class LocalFixtureBridge: MirsaTokenHandoffBridge {
        let expected: String
        let team: String
        let handle: String
        var operations = 0
        var validations = 0
        var commits = 0
        var discards = 0
        init(expected: String, team: String, run: UUID) {
            self.expected = expected; self.team = team; handle = "local-fixture-" + run.uuidString
        }
        var account: [String: Any] {
            ["team_id": team, "email": "fixture@example.invalid", "session_validated": true,
             "certificate_loaded": false, "email_verified": false]
        }
        func beginAccountOperation() throws -> UInt64 {
            guard operations == 0 else { throw MirsaTokenHandoffWire.Failure.changed }
            operations += 1; return 1
        }
        func validateDeveloperSession(_ stateJSON: String, activationLease: UInt64) async throws -> [String: Any] {
            guard stateJSON.utf8.count < 4096, stateJSON == expected, activationLease == 1,
                  operations == 1, validations == 0 else { throw MirsaTokenHandoffWire.Failure.invalid }
            validations += 1
            return ["validation_handle": handle, "token_expiry": 0, "account": account]
        }
        func commitDeveloperSession(_ supplied: String) throws -> [String: Any] {
            guard supplied == handle, validations == 1, commits == 0 else { throw MirsaTokenHandoffWire.Failure.changed }
            commits += 1; return account
        }
        func discardDeveloperSession(_ supplied: String) { discards += 1 }
    }

    // Replacement evidence contains only public fixture metadata, never Keychain/session bytes.
    private struct ReplacementMarker: Codable, Equatable {
        let run: UUID
        let nonce: UUID
        let pid: Int32
        let build: String
        let identity: String
    }
    private var replacementMarker: ReplacementMarker?
    private var replacementDirectory: URL?

    private func checkReplacementMarker(run: UUID, phase: String, identity: String) throws {
        guard ProcessInfo.processInfo.environment["MIRSA_SESSION_REPLACEMENT50"] == "1" else { return }
        let fm = FileManager.default
        let directory = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                   appropriateFor: nil, create: phase == "seed")
            .appendingPathComponent("MirsaReplacement50-" + run.uuidString, isDirectory: true)
        let url = directory.appendingPathComponent("marker.json")
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              !build.isEmpty else { throw MirsaTokenHandoffWire.Failure.invalid }
        if phase == "seed" {
            guard !fm.fileExists(atPath: directory.path) else { throw MirsaTokenHandoffWire.Failure.changed }
            try fm.createDirectory(at: directory, withIntermediateDirectories: false)
            let marker = ReplacementMarker(run: run, nonce: UUID(), pid: getpid(), build: build, identity: identity)
            try JSONEncoder().encode(marker).write(to: url, options: .atomic)
            guard try JSONDecoder().decode(ReplacementMarker.self, from: Data(contentsOf: url)) == marker else {
                throw MirsaTokenHandoffWire.Failure.storage
            }
            replacementMarker = marker
        } else {
            // No create, reseed, fallback or marker rewrite in the replacement process.
            let marker = try JSONDecoder().decode(ReplacementMarker.self, from: Data(contentsOf: url))
            guard marker.run == run, marker.identity == identity, marker.pid != getpid(),
                  marker.build != build else { throw MirsaTokenHandoffWire.Failure.changed }
            replacementMarker = marker
        }
        replacementDirectory = directory
    }

    private func writeReplacementReceipt() {
        guard let directory = replacementDirectory, let marker = replacementMarker,
              let phase = ProcessInfo.processInfo.environment["MIRSA_SESSION_RESET_PHASE"] else { return }
        let proof: [String: Any] = ["schema": 1, "scope": "synthetic-simulator-only",
            "run": marker.run.uuidString, "marker": marker.nonce.uuidString,
            "phase": phase, "result": result, "process": process, "identity": identitySummary,
            "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "seedPID": marker.pid, "seedBuild": marker.build, "counters": counters]
        // Failure to write evidence fails the external gate via its bounded receipt wait.
        if let data = try? JSONSerialization.data(withJSONObject: proof, options: [.sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent(phase + "-receipt.json"), options: .atomic)
        }
    }

    func run() async {
        guard !ran else { return }; ran = true
        guard MirsaSessionProcessReset46Harness.active, let runID = MirsaSessionProcessReset46Harness.runID else {
            result = "FAIL: inactive"; return
        }
        process = "\(getpid())|\(processNonce)"
        // SwiftUI's initial task may precede didBecomeActive. Bound this fixture-only wait.
        for _ in 0..<50 {
            if UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        defer { writeReplacementReceipt() }
        var stage = "runtime-identity"
        do {
            // No fake/migrated access group. Simulator must expose its actual signed identity or fail.
            let identity = try MirsaTokenHandoff.runtimeIdentity()
            identitySummary = [identity.bundleID, identity.teamID, identity.applicationIdentifier, identity.keychainGroup].joined(separator: "|")
            let store = MirsaTokenHandoffKeychain.processResetFixture(group: identity.keychainGroup, runID: runID)
            let object: [String: Any] = ["schema_version": 1, "email": "fixture@example.invalid", "adsid": "123456789",
                "xcode_auth_token": "PUBLIC-SYNTHETIC-" + runID.uuidString, "token_duration": 0, "token_expiry": 0,
                "team_id": identity.teamID, "anisette_url": "https://fixture.invalid",
                "anisette_state": Data("PUBLIC-SYNTHETIC-ADI".utf8).base64EncodedString()]
            stage = "canonical-fixture"
            let data = try MirsaTokenHandoffWire.canonicalData(object)
            guard let json = String(data: data, encoding: .utf8) else { throw MirsaTokenHandoffWire.Failure.invalid }
            let lease = UUID()
            var published: [String: Any]?
            let local = LocalFixtureBridge(expected: json, team: identity.teamID, run: runID)
            bridge = local
            let receiver = MirsaTokenHandoff(identity: { identity }, store: { group in
                // Exact production checked Keychain implementation, not an in-memory mock.
                precondition(group == identity.keychainGroup)
                return MirsaTokenHandoffKeychain.processResetFixture(group: group, runID: runID)
            }, files: { _ in NoFiles() }, protectedData: { UIApplication.shared.isProtectedDataAvailable },
                sessionActive: { local.commits == 1 }, publish: { account, candidateLease in
                    if candidateLease == lease { published = account }
                }, acquireLease: { restoring in restoring ? lease : nil }, ownsLease: { $0 == lease },
                foreground: { UIApplication.shared.applicationState == .active }, clock: { 2000 })
            self.receiver = receiver; receiver.bridge = local
            let phase = ProcessInfo.processInfo.environment["MIRSA_SESSION_RESET_PHASE"]
            stage = "replacement-container-marker"
            try checkReplacementMarker(run: runID, phase: phase ?? "", identity: identitySummary)
            if phase == "seed" {
                stage = "seed-read"
                let prior = try store.load()
                // Refuse ANY existing material. CI must create an isolated disposable simulator.
                guard prior == MirsaTokenHandoffState() else { throw MirsaTokenHandoffWire.Failure.storage }
                stage = "seed-persist"
                try receiver.persistOwnDeveloperSession(json)
                stage = "seed-readback"
                let checked = try store.load()
                guard checked.active?.stateJSON == data, checked.active?.identity == identity,
                      checked.active?.tokenExpiry == 0, checked.pending == nil,
                      local.operations == 0, local.validations == 0, local.commits == 0, published == nil else {
                    throw MirsaTokenHandoffWire.Failure.storage
                }
                counters = "operations=0;validations=0;commits=0;discards=0"
                result = "SEEDED"
            } else {
                stage = "restore-read"
                let before = try store.load()
                guard before.active?.stateJSON == data, before.active?.identity == identity,
                      before.active?.tokenExpiry == 0, before.pending == nil else { throw MirsaTokenHandoffWire.Failure.storage }
                stage = "restore-validate"
                await receiver.foregrounded()
                guard local.operations == 1, local.validations == 1, local.commits == 1, local.discards == 0,
                      published?["team_id"] as? String == identity.teamID,
                      published?["email"] as? String == "fixture@example.invalid",
                      published?["session_validated"] as? Bool == true,
                      published?["certificate_loaded"] as? Bool == false,
                      published?["email_verified"] as? Bool == false,
                      try store.load() == before else { throw MirsaTokenHandoffWire.Failure.changed }
                counters = "operations=1;validations=1;commits=1;discards=0"
                result = "RESTORED_LOCAL_FIXTURE"
            }
        } catch {
            // Never serialize errors or token material to diagnostic/UI output.
            // Fixed stage names and booleans only, never error descriptions or credentials.
            let active = UIApplication.shared.applicationState == .active
            let unlocked = UIApplication.shared.isProtectedDataAvailable
            result = "FAIL: " + stage + ";active=" + String(active) + ";unlocked=" + String(unlocked)
        }
    }
}
#endif
