#!/usr/bin/env python3
"""Compile production worker-side native logging relay and exercise bounded drains."""
from pathlib import Path
import os, shlex, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
production = (root / 'ios-app/Apps/MirsaNativeLogRelay62.swift').read_text()
stubs = '''
@MainActor enum AppViewModel { static var sharedLogSink: ((String) -> Void)? }
'''
test = r'''
@main struct Check {
    @MainActor static func main() async {
        var batches = 0
        var received: [String] = []
        var completion: CheckedContinuation<Void, Never>?
        let relay = MirsaNativeLogRelay62(interval: 0.001, batchLimit: 128) { batch in
            precondition(!batch.isEmpty && batch.count <= 128)
            batches += 1
            received.append(contentsOf: batch)
            if received.count == 10000 { completion?.resume(); completion = nil }
        }
        let start = ProcessInfo.processInfo.systemUptime
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            completion = c
            for i in 0..<10000 { relay.submit(String(i)) }
            precondition(received.isEmpty, "producer must not publish synchronously")
        }
        precondition(received == (0..<10000).map(String.init), "all lines, exact order")
        precondition(batches == 79, "bounded batches, no task per native line")
        print("PASS native-log62 10000 lines, 79 bounded main-queue deliveries, lossless FIFO; host elapsed", ProcessInfo.processInfo.systemUptime-start)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            AppViewModel.sharedLogSink = { line in
                precondition(line == "after-drain")
                c.resume()
            }
            MirsaNativeLogRelay62.shared.submit("after-drain")
        }
    }
}
'''
runner = shlex.split(os.environ.get('SWIFT_RUNNER',''))
with tempfile.TemporaryDirectory() as tmp:
    source, binary = Path(tmp)/'test.swift', Path(tmp)/'test'
    source.write_text(production+'\n'+stubs+test)
    subprocess.run(runner+['swiftc','-parse-as-library','-swift-version','5',str(source),'-o',str(binary)],check=True,timeout=60)
    subprocess.run(runner+[str(binary)],check=True,timeout=20)
