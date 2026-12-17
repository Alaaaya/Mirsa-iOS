#!/usr/bin/env python3
"""Execute the production event relay with portable event stubs, no UIKit."""
from pathlib import Path
import subprocess, tempfile, os, shlex
root = Path(__file__).resolve().parents[1]
production = (root / "ios-app/Apps/MirsaSigningEventRelay62.swift").read_text()
stubs = """
enum Stage: Int { case preparing, signing, packaging
var order: Int { rawValue }
}
struct PersonalSigningEvent {
var stage: Stage
var diagnosticLine: String? = nil
var fraction: Double? = nil
}
"""
tests = """
@main struct Check {
@MainActor static func main() async throws {
var events: [PersonalSigningEvent] = []
let relay = MirsaSigningEventRelay62 { events.append($0) }
let start = ProcessInfo.processInfo.systemUptime
for i in 0..<10000 {
relay.submit(.init(stage: .signing, fraction: Double(i)/9999))
relay.submit(.init(stage: .signing, diagnosticLine: "line \\(i)"))
}
precondition(events.isEmpty, "producer must not publish inline")
try await Task.sleep(nanoseconds: 160_000_000)
precondition(events.count == 2, "burst should produce one log batch and one progress")
precondition(events[0].diagnosticLine!.components(separatedBy: "\\n").count == 10000)
precondition(events[1].fraction == 1)
relay.submit(.init(stage: .packaging, fraction: 0.5))
relay.submit(.init(stage: .signing, fraction: 0.1))
relay.finish()
precondition(events.last!.stage == .packaging, "no stage regression")
let count = events.count
relay.submit(.init(stage: .packaging, fraction: 1))
try await Task.sleep(nanoseconds: 160_000_000)
precondition(events.count == count, "no publication after finish")
print("PASS UI relay62 burst, log preservation, latest progress, stage order, final flush, closed state; elapsed", ProcessInfo.processInfo.systemUptime-start)
}
}
"""
with tempfile.TemporaryDirectory() as directory:
    source = Path(directory) / "check.swift"
    binary = Path(directory) / "check"
    source.write_text(production + "\n" + stubs + tests)
    subprocess.run(shlex.split(os.environ.get("SWIFT_RUNNER", "")) + ["swiftc", "-parse-as-library", "-swift-version", "5", str(source), "-o", str(binary)], check=True)
    subprocess.run(shlex.split(os.environ.get("SWIFT_RUNNER", "")) + [str(binary)], check=True)
