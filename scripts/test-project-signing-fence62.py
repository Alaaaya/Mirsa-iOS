#!/usr/bin/env python3
"""Run actual signing start/Task lifetime with production project fence offline.
UIKit/progress/OTA transport are doubles, not signing, Apple or device evidence.
The complete production start body is used, including every defer/early return.
"""
from pathlib import Path
import os, shlex, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
operation = (root/'ios-app/Apps/PersonalSigningOperation.swift').read_text()
start = operation[operation.index('    func start(projectID:'):operation.index('    /// Shared reducer')]
source = r'''
import Foundation
func personalText(_ a: String, _ b: String) -> String { a }
enum UIBackgroundTaskIdentifier { case invalid, active }
@MainActor final class UIApplication {
    static let shared = UIApplication()
    func beginBackgroundTask(withName: String, expirationHandler: @escaping () -> Void) -> UIBackgroundTaskIdentifier { .active }
}
enum PersonalIdentityVault { struct Material {} }
enum LinkedDeviceNotifications { struct Plan { let linkedBundleID: String; let linkedName: String } }
struct PersonalProjectOptions { var attemptID = UUID(); var translateToArabic = false }
struct PendingImport { let sourceBundleID: String? = nil; let bundleID = "org.test" }
struct SigningCollisionError: Error { let names: [String] }
@MainActor final class AppsStore { var busy: String? }
@MainActor final class PortableBackup43Ownership {
    typealias MutationLease = UUID
    static let shared = PortableBackup43Ownership()
    var active = Set<UUID>(); var blocked = false
    func beginMutation() throws -> UUID {
        if blocked { throw CocoaError(.fileWriteNoPermission) }
        let lease = UUID(); active.insert(lease); return lease
    }
    func endMutation(_ lease: UUID) { precondition(active.remove(lease) != nil) }
}
@MainActor final class PersonalAppsLibrary {
    static let shared = PersonalAppsLibrary()
    func mutationTicket(for project: UUID) throws -> PersonalProjectMutationFence.Ticket {
        try PersonalProjectMutationFence.shared.ticket(for: project)
    }
}
@MainActor enum MirsaManagedTmp {
    static var cleanupCount = 0
    static func end(_ url: URL) { cleanupCount += 1 }
}
@MainActor final class MirsaOperationProgress {
    enum Phase { case preparing }
    static let shared = MirsaOperationProgress()
    func begin(appID: String, phase: Phase) -> UUID { UUID() }
    func update(_ id: UUID, phase: Phase, fraction: Double) {}
    func finish(_ id: UUID) {}
}
@MainActor final class MirsaInstallActivity {
    enum Phase { case preparing }
    static let shared = MirsaInstallActivity()
    var operationID: String?
    func begin(title: String, phase: Phase) -> String { "test" }
    func handoffToInstaller() {}
}
enum PersonalSigningLabels { static func stage(_ stage: Operation.Stage) -> String { String(describing: stage) } }
@MainActor final class MirsaCompletionFeedback {
    static let shared = MirsaCompletionFeedback()
    static func outcome(for error: Error) -> Bool { false }
    func finish(operationID: UUID, outcome: Bool) {}
}
final class PersonalSigningControl {
    var cancelled = false
    func checkpoint() throws { if cancelled { throw CocoaError(.userCancelled) } }
}
@MainActor enum CertificateInstall {
    struct Identity { let material: PersonalIdentityVault.Material; let id: String }
    static var identity: Identity? = nil
    static func resolve() async throws -> Identity? { identity }
}
@MainActor enum CertificateOTA {
    static var calls = 0
    static var gate: CheckedContinuation<Void, Never>?
    static var fail = false
    static func install(source: URL, sourceIsArchive: Bool, control: PersonalSigningControl,
        material: PersonalIdentityVault.Material?, options: PersonalProjectOptions, projectID: UUID?,
        signingProgress: (Int) -> Void, retainedArchive: (URL) -> Void,
        certificateSlotID: String?, autoUpdateSourceBundleID: String?, autoUpdatePendingImport: PendingImport?) async throws -> Bool {
        calls += 1
        await withCheckedContinuation { gate = $0 }
        if fail { throw CocoaError(.fileReadCorruptFile) }
        retainedArchive(source)
        return true
    }
}
@MainActor final class Operation {
    enum Stage { case preparing, failed, handedOff }
    struct Result { let url: URL }
    struct State {
        let id: UUID; let projectID: UUID
        var selectedTweakIDs: [UUID] = []
        var requestedTranslateToArabic: Bool = false
        var linkedPlan: LinkedDeviceNotifications.Plan? = nil
        var running = true; var stage: Stage = .preparing
        var error: String?; var result: Result?; var fraction: Double?
        var signedArchive: URL?; var stoppedByUser = false; var collisionNames: [String] = []
        var stageStartedAt = Date(); let startedAt = Date()
        var projectMutationTicket: PersonalProjectMutationFence.Ticket?
        static func source(for stage: Operation.Stage) -> String { "System" }
        mutating func addLog(_ source: String, _ text: String, level: String = "I") {}
    }
    var state: State?; var running: Bool { state?.running == true }
    var control: PersonalSigningControl?; var lastActivityStage: Stage?
    var activityID: String?; var backgroundID: UIBackgroundTaskIdentifier = .invalid
    func expire(id: UUID) {}
    func receive(_ event: Int, id: UUID, operation: UUID) {}
    func finishActivity(success: Bool) {}
    func endBackgroundTime() { backgroundID = .invalid }
''' + start + r'''
}
@main struct Check {
    @MainActor static func main() async throws {
        let fence = PersonalProjectMutationFence.shared, root = PortableBackup43Ownership.shared
        let one = UUID(), other = UUID(), missing = UUID()
        let input = URL(fileURLWithPath: "/test-fixture-only.ipa")
        func invoke(_ op: Operation, _ id: UUID, material: PersonalIdentityVault.Material? = .init(), pending: PendingImport? = nil) {
            op.start(projectID: id, title: "Test", input: input, material: material, pairingPath: "", options: .init(), pendingImport: pending)
        }
        func rejects(_ body: () throws -> Void) { do { try body(); preconditionFailure("expected rejection") } catch {} }
        for policy in [PersonalProjectPolicy(isLocked: true), PersonalProjectPolicy(isArchived: true)] {
            try fence.replaceSnapshot([one: policy])
            let op = Operation(); invoke(op, one)
            precondition(op.state?.stage == .failed && op.state?.running == false)
            precondition(CertificateOTA.calls == 0 && root.active.isEmpty && MirsaManagedTmp.cleanupCount == 0)
        }
        let absent = Operation(); invoke(absent, missing)
        precondition(absent.state?.stage == .failed && root.active.isEmpty)
        try fence.replaceSnapshot([one: .init(), other: .init()])
        root.blocked = true
        let denied = Operation(); invoke(denied, one)
        precondition(denied.state?.stage == .failed)
        root.blocked = false
        // Root denial must release the already-acquired project lease.
        try fence.setPolicy(.init(isLocked: true), for: one) { _ in }
        try fence.setPolicy(.init(), for: one) { _ in }
        let op = Operation(); invoke(op, one)
        let attempt = op.state!.id
        let ticket = op.state!.projectMutationTicket!
        while CertificateOTA.gate == nil { await Task.yield() }
        rejects { try fence.setPolicy(.init(isLocked: true), for: one) { _ in } }
        rejects { _ = try fence.begin(fence.ticket(for: one), exclusive: true) }
        rejects { try fence.replaceSnapshot([:]) }
        precondition(root.active.count == 1)
        let otherLease = try fence.begin(fence.ticket(for: other)); fence.end(otherLease)
        invoke(op, other)
        precondition(op.state?.id == attempt && CertificateOTA.calls == 1)
        CertificateOTA.gate!.resume(); CertificateOTA.gate = nil
        while op.running || !root.active.isEmpty { await Task.yield() }
        precondition(op.state?.stage == .handedOff)
        try fence.setPolicy(.init(isLocked: true), for: one) { _ in }
        try fence.setPolicy(.init(), for: one) { _ in }
        rejects { _ = try fence.begin(ticket) }
        CertificateOTA.fail = true
        let failed = Operation(); invoke(failed, one)
        while CertificateOTA.gate == nil { await Task.yield() }
        CertificateOTA.gate!.resume(); CertificateOTA.gate = nil
        while failed.running || !root.active.isEmpty { await Task.yield() }
        precondition(failed.state?.stage == .failed)
        try fence.setPolicy(.init(isLocked: true), for: one) { _ in }
        // Early identity selection return also releases root and project leases.
        try fence.setPolicy(.init(), for: one) { _ in }
        let selection = Operation(); invoke(selection, one, material: nil)
        while selection.running || !root.active.isEmpty { await Task.yield() }
        try fence.setPolicy(.init(isLocked: true), for: one) { _ in }
        // Non-project pending imports keep their existing root-only protocol.
        CertificateOTA.fail = false
        let pending = Operation(); invoke(pending, missing, pending: .init())
        while CertificateOTA.gate == nil { await Task.yield() }
        precondition(pending.state?.projectMutationTicket == nil && root.active.count == 1)
        CertificateOTA.gate!.resume(); CertificateOTA.gate = nil
        while pending.running || !root.active.isEmpty { await Task.yield() }
        precondition(pending.state?.stage == .handedOff)
        print("PASS actual signing start/Task: locked/archive/missing deny before I/O; root-failure rollback; async lifetime; exclusive delete/transition/restore exclusion; unrelated project; duplicate start; stale result; throw and selection release; pending-import separation")
    }
}
'''
runner = shlex.split(os.environ.get('SWIFT_RUNNER', ''))
with tempfile.TemporaryDirectory() as temp:
    main, binary = Path(temp)/'check.swift', Path(temp)/'check'
    main.write_text(source)
    production = [root/'ios-app/Apps'/name for name in ['PersonalLibraryApp.swift','PersonalProjectMutationFence.swift']]
    subprocess.run(runner+['swiftc','-parse-as-library','-swift-version','5']+list(map(str,production))+[str(main),'-o',str(binary)],check=True,timeout=90)
    subprocess.run(runner+[str(binary)],check=True,timeout=30)
# These are graph wiring guards, not native UI execution.
view = (root/'ios-app/Apps/PersonalProjectDetailView.swift').read_text()
assert 'let projectLease = try fence.begin(projectTicket)' in view
assert 'let callbackLease = try? fence.begin(projectTicket)' in view
assert 'let ticket = state.projectMutationTicket' in view
assert view.count('defer { ownership.endMutation(mutation); fence.end(projectLease) }') == 2
assert view.count('defer { fence.end(projectLease) }') >= 3
print('PASS detail project-fence source wiring (not native UI proof)')
