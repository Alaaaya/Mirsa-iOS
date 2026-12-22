import Foundation

@main enum Contract68Fixture {
    static func main() throws {
        let id = UUID()
        let request = MirsaJITRequest68(nonce: id, hostPID: 42, hostBundleID: "com.example.mirsa",
            hostExecutable: "/private/var/containers/A/Mirsa.app/Mirsa",
            issuedAt: 100, expiresAt: 160, pairing: Data([1,2,3]), targetHost: "10.7.0.1")
        precondition(request.valid(now: 110, helperPID: 43, helperBundleID: "com.example.mirsa.jithelper"))
        precondition(!request.valid(now: 110, helperPID: 42, helperBundleID: "com.example.mirsa.jithelper"))
        precondition(!request.valid(now: 110, helperPID: 43, helperBundleID: "com.example.other.jithelper"))
        precondition(!request.valid(now: 161, helperPID: 43, helperBundleID: "com.example.mirsa.jithelper"))
        let encoded = try JSONEncoder().encode(request)
        let json = try JSONSerialization.jsonObject(with: encoded) as! [String:Any]
        precondition(json["hostPID"] as? Int == 42)
        precondition(json["hostBundleID"] as? String == "com.example.mirsa")
        let receipt = MirsaJITReceipt68(nonce: id, hostPID: 42, helperPID: 43, status: "detached")
        precondition(MirsaJITAcceptance68.accepts(receipt, request: request, currentPID: 42, now: 111, probeSucceeded: true))
        precondition(!MirsaJITAcceptance68.accepts(receipt, request: request, currentPID: 44, now: 111, probeSucceeded: true))
        precondition(!MirsaJITAcceptance68.accepts(receipt, request: request, currentPID: 42, now: 161, probeSucceeded: true))
        precondition(!MirsaJITAcceptance68.accepts(receipt, request: request, currentPID: 42, now: 111, probeSucceeded: false))
        let fake = MirsaJITReceipt68(nonce: UUID(), hostPID: 42, helperPID: 43, status: "detached")
        precondition(!MirsaJITAcceptance68.accepts(fake, request: request, currentPID: 42, now: 111, probeSucceeded: true))
        let selfReceipt = MirsaJITReceipt68(nonce: id, hostPID: 42, helperPID: 42, status: "detached")
        precondition(!MirsaJITAcceptance68.accepts(selfReceipt, request: request, currentPID: 42, now: 111, probeSucceeded: true))
        let notDetached = MirsaJITReceipt68(nonce: id, hostPID: 42, helperPID: 43, status: "attach_unconfirmed")
        precondition(!MirsaJITAcceptance68.accepts(notDetached, request: request, currentPID: 42, now: 111, probeSucceeded: true))
        var lease = MirsaJITLease68(pid:42, deadline:160)
        precondition(lease.consume(currentPID:42,now:112,probeSucceeded:true))
        precondition(!lease.consume(currentPID:42,now:113,probeSucceeded:true))
        var restarted = MirsaJITLease68(pid:42,deadline:160)
        precondition(!restarted.consume(currentPID:43,now:112,probeSucceeded:true))
        var failed = MirsaJITLease68(pid:42,deadline:160)
        precondition(!failed.consume(currentPID:42,now:112,probeSucceeded:false))
        precondition(!failed.consume(currentPID:42,now:113,probeSucceeded:true))
        precondition(!MirsaJITAvailability68.helperTransportEnabled)
        for major in 0...40 {
            precondition(MirsaJITAvailability68.outcome(current: false, osMajor: major) == .cancelled)
            switch MirsaJITAvailability68.outcome(current: true, osMajor: major) {
            case .unavailable(let reason):
                precondition(reason.contains("No debugger attachment was attempted."))
            case .cancelled: preconditionFailure("current request must explain unavailability")
            }
        }
        print("JIT68 Foundation contract, disabled transport and one-use lease fixtures passed")
        if CommandLine.arguments.count == 2 { try encoded.write(to: URL(fileURLWithPath:CommandLine.arguments[1])) }
    }
}
