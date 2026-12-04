import Foundation
import UIKit
import Network
import AirliftFFI

/// Standalone RPPairing host wrapper (no full-app dependencies).
final class Pairing {
    static let shared = Pairing()
    private var netService: NetService?
    private var onPin: ((String) -> Void)?
    private static let irkKey = "pairHostAltIRK"

    static var filePath: String {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("aircard_pairing.plist").path
    }
    private static func nonEmpty(_ p: String) -> Bool {
        ((try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int) ?? 0) > 0
    }
    /// Same order as the full app: aircard_pairing.plist, else airlift_pairing.plist (copied to the canonical path).
    static var hasFile: Bool {
        if nonEmpty(filePath) { return true }
        let alt = (filePath as NSString).deletingLastPathComponent + "/airlift_pairing.plist"
        guard nonEmpty(alt), let d = FileManager.default.contents(atPath: alt) else { return false }
        return (try? d.write(to: URL(fileURLWithPath: filePath), options: [.atomic, .completeFileProtection])) != nil
    }

    /// Imports an existing pairing file (same targets as the full app: aircard_pairing.plist + airlift_pairing.plist).
    static func importFile(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty, data.count <= 1 << 20,
              (try? PropertyListSerialization.propertyList(from: data, format: nil)) != nil else { throw SetupError.msg("ملف الربط غير صالح") }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try data.write(to: docs.appendingPathComponent("aircard_pairing.plist"), options: [.atomic, .completeFileProtection])
        try data.write(to: docs.appendingPathComponent("airlift_pairing.plist"), options: [.atomic, .completeFileProtection])
    }

    func run(onPin: @escaping (String) -> Void) async throws -> String {
        self.onPin = onPin
        try await LocalNetwork.request()
        await MainActor.run { UIApplication.shared.isIdleTimerDisabled = true }
        defer { Task { @MainActor in UIApplication.shared.isIdleTimerDisabled = false } }
        let out = Self.filePath
        let irk = UserDefaults.standard.string(forKey: Self.irkKey) ?? ""
        let ctx = Unmanaged.passRetained(self).toOpaque()
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                var r = ALPairResult()
                let rc = "0.0.0.0".withCString { b in "Mirsa".withCString { n in "Mac17,7".withCString { m in out.withCString { o in irk.withCString { i in
                    al_pairing_run_host(b, 0, n, m, o, i, { c, sid, port, ks, vs, cnt in
                        guard let c, let sid else { return }
                        let me = Unmanaged<Pairing>.fromOpaque(c).takeUnretainedValue()
                        var txt: [String: Data] = [:]
                        if let ks, let vs { for i in 0..<Int(cnt) { if let k = ks[i], let v = vs[i] { txt[String(cString: k)] = Data(String(cString: v).utf8) } } }
                        let id = String(cString: sid)
                        DispatchQueue.main.async { me.advertise(id, Int32(port), txt) }
                    }, { pin, c in
                        guard let c, let pin else { return }
                        let me = Unmanaged<Pairing>.fromOpaque(c).takeUnretainedValue()
                        let s = String(cString: pin)
                        DispatchQueue.main.async { UIPasteboard.general.string = s; me.onPin?(s) }
                    }, ctx, &r)
                }}}}}
                let err = r.error.map { String(cString: $0) } ?? ""
                let issued = r.host_alt_irk_hex.map { String(cString: $0) } ?? ""
                al_pairing_result_free(&r)
                Unmanaged<Pairing>.fromOpaque(ctx).release()
                DispatchQueue.main.async { self.netService?.stop(); self.netService = nil }
                if rc == 0, Self.hasFile {
                    if !issued.isEmpty { UserDefaults.standard.set(issued, forKey: Self.irkKey) }
                    cont.resume(returning: out)
                } else {
                    cont.resume(throwing: SetupError.msg(err.isEmpty ? "فشل الربط" : err))
                }
            }
        }
    }

    private func advertise(_ id: String, _ port: Int32, _ txt: [String: Data]) {
        netService?.stop()
        let s = NetService(domain: "", type: "_remotepairing-pairable-host._tcp.", name: id, port: port)
        s.setTXTRecord(NetService.data(fromTXTRecord: txt))
        s.publish()
        netService = s
    }

}

enum LocalNetwork {
    /// Triggers the Local Network prompt; throws if denied.
    static func request() async throws {
        let b = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: nil), using: .tcp)
        let service = NetService(domain: "local.", type: "_remotepairing._tcp.", name: "mirsa-setup-probe", port: 9)
        service.publish()
        defer { service.stop(); b.cancel() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            var done = false
            let q = DispatchQueue(label: "ln")
            b.stateUpdateHandler = { st in
                guard !done else { return }
                switch st {
                case .ready: done = true; c.resume()
                case .waiting(let e): done = true; c.resume(throwing: SetupError.msg("اسمح بالشبكة المحلية من الإعدادات (" + e.localizedDescription + ")"))
                case .failed(let e): done = true; c.resume(throwing: e)
                default: break
                }
            }
            b.start(queue: q)
        }
    }
}

enum SetupError: LocalizedError {
    case msg(String)
    var errorDescription: String? { if case .msg(let m) = self { return m }; return nil }
}
