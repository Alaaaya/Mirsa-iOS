#!/usr/bin/env python3
"""Production reducer/sink execution plus explicit on-screen diagnostic wiring guards."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
operation = (root/"ios-app/Apps/PersonalSigningOperation.swift").read_text()
runtime = (root/"ios-app/Apps/RuntimeArabicTranslation.swift").read_text()
view = (root/"ios-app/Apps/ProjectInstallLogView.swift").read_text()
bridge = (root/"ios-app/Apps/IPAEditorService.swift").read_text()
signer = (root/"ios-app/Apps/PersonalCertificateView.swift").read_text()
ota = (root/"ios-app/Apps/CertificateOTA.swift").read_text()
assert operation.index("if let line = event.diagnosticLine") < operation.index("guard running, event.stage.order")
assert 'addLog("Diagnostics", line, level: "I")' in operation
assert 'guard var next = state, next.id == id' in operation
assert 'UIPasteboard.general.string = state.log.map' in view
assert '.joined(separator: "\\n")' in view
assert 'mirsa.project.install-log.copy' in view
assert 'ForEach(state.log)' in view
assert bridge.index('payload["diagnostics"]') < bridge.index('result["ok"]')
assert 'installDiagnosticSink' in signer and 'restoreDiagnosticSink(previousDiagnostics)' in signer
assert 'installDiagnosticSink' in ota and 'restoreDiagnosticSink(previous)' in ota
assert 'prepare-read-source-ipa-validation' in ota
assert 'prepare-source-copy=none archive-reused-directly' in ota
assert 'prepare-enumerate-app' in signer
# Execute the actual production reducer, not a rewritten model. Peripheral labels/types are stubs.
stage_state = operation[operation.index("    enum Stage:"):operation.index("    @Published private(set) var state:")]
event = operation[operation.index("struct PersonalSigningEvent {"):operation.index("/// Shared only for cooperative")]
receive = operation[operation.index("    func record("):operation.index("    private func finishActivity(")].replace("private func receive", "func receive")
sink = runtime[runtime.index("    // Attempt-scoped"):runtime.index("    static func manifest(")]
source = """
import Foundation
func personalText(_ en: String, _ ar: String) -> String { en }
enum LinkedDeviceNotifications { struct Plan {} }
enum PersonalCertificateSigner { struct Result {} }
struct RuntimeTranslationProgress: Equatable {}
struct OTAUploadReason: Equatable { var english = ""; var arabic = "" }
enum PersonalSigningLabels {
    static func stage(_ stage: PersonalSigningOperation.Stage) -> String { stage.rawValue }
    static func translationProgress(_ progress: RuntimeTranslationProgress) -> String { "translation" }
}
final class MirsaOperationProgress {
    enum Phase { case preparing, signing, installing }
    static let shared = MirsaOperationProgress()
    var updates = 0
    func update(_ id: UUID, phase: Phase, fraction: Double?, stageLabel: String) { updates += 1 }
}
final class MirsaInstallActivity {
    enum Phase { case preparing, signing, installing }
    static let shared = MirsaInstallActivity()
    var operationID: UUID?; var phases = 0; var updates = 0
    func setPhase(_ phase: Phase) { phases += 1 }
    func updateProgress(_ fraction: Double?) { updates += 1 }
}
final class PersonalSigningOperation {
""" + stage_state + """
    var state: State?
    var activityID: UUID?
    var lastActivityStage: Stage?
    init(_ state: State) { self.state = state }
""" + receive + "\n}\n" + event + "\nenum RuntimeOriginalIPA {\n" + sink + "\n}\n" + r"""
var state = PersonalSigningOperation.State(id: UUID(), projectID: UUID())
precondition(state.apply(.signing(completed: 3, total: 5)))
let before = state.log.count
let started = state.stageStartedAt
precondition(state.apply(PersonalSigningEvent(stage: .preparing, diagnosticLine: "prep read=0.1s")))
precondition(state.stage == .signing && state.completedUnits == 3 && state.totalUnits == 5)
precondition(state.fraction == 0.6 && state.stageStartedAt == started)
precondition(state.log.count == before + 1 && state.log.last?.level == "I")
precondition(state.apply(PersonalSigningEvent(stage: .packaging, fraction: 0.5)))
precondition(state.apply(PersonalSigningEvent(stage: .preparing, diagnosticLine: "archive close=0.2s")))
precondition(state.stage == .packaging && state.fraction == 0.5)
state.running = false
precondition(state.apply(PersonalSigningEvent(stage: .preparing, diagnosticLine: "late cleanup")))
precondition(!state.running && state.stage == .packaging && state.fraction == 0.5)
let receiver = PersonalSigningOperation(state)
let activityID = UUID()
receiver.activityID = activityID
MirsaInstallActivity.shared.operationID = activityID
let logsBefore = receiver.state!.log.count
receiver.receive(PersonalSigningEvent(stage: .preparing, diagnosticLine: "late info"), id: state.id, operation: UUID())
precondition(receiver.state!.log.count == logsBefore + 1)
precondition(MirsaOperationProgress.shared.updates == 0 && MirsaInstallActivity.shared.phases == 0 && MirsaInstallActivity.shared.updates == 0)
receiver.receive(PersonalSigningEvent(stage: .preparing, diagnosticLine: "stale attempt"), id: UUID(), operation: UUID())
precondition(receiver.state!.log.count == logsBefore + 1)
receiver.state!.running = true
receiver.receive(PersonalSigningEvent(stage: .serving), id: state.id, operation: UUID())
precondition(receiver.state!.stage == .serving)
precondition(MirsaOperationProgress.shared.updates == 1 && MirsaInstallActivity.shared.phases == 1 && MirsaInstallActivity.shared.updates == 1)
var first: [String] = [], nested: [String] = []
let previous = RuntimeOriginalIPA.installDiagnosticSink { first.append($0) }
RuntimeOriginalIPA.diagnosticLine("first")
let inner = RuntimeOriginalIPA.installDiagnosticSink { nested.append($0) }
RuntimeOriginalIPA.diagnosticLine("nested")
RuntimeOriginalIPA.restoreDiagnosticSink(inner)
RuntimeOriginalIPA.diagnosticLine("restored")
let done = DispatchSemaphore(value: 0)
Thread.detachNewThread {
    RuntimeOriginalIPA.diagnosticLine("other thread must not leak")
    done.signal()
}
precondition(done.wait(timeout: .now() + 5) == .success)
RuntimeOriginalIPA.restoreDiagnosticSink(previous)
RuntimeOriginalIPA.diagnosticLine("outside must not leak")
precondition(first == ["first", "restored"] && nested == ["nested"])
print("PASS diagnostics42 production reducer Info visibility, late events, stage preservation and attempt-local synchronous sink")
"""
with tempfile.TemporaryDirectory() as directory:
    source_path = Path(directory)/"main.swift"
    source_path.write_text(source)
    binary = Path(directory)/"diagnostics"
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5", str(source_path), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
print("PASS diagnostics42 actual certificate route and processing copy-log source wiring")
