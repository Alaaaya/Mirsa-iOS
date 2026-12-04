import Foundation
import AirliftFFI

enum SideloadLite {
    static func configure() {
        let store = ALKeyValueStore(
            ctx: nil,
            get: { _, key in
                guard let key else { return nil }
                let name = String(cString: key)
                let value = name == "setup.secure-transfer.v1" ? SecureTransfer.storageValue(name) : SessionStore.get("kv." + name)
                guard let v = value else { return nil }
                return strdup(v)
            },
            set: { _, key, value in
                guard let key, String(cString: key) != "setup.secure-transfer.v1" else { return }
                SessionStore.set("kv." + String(cString: key), value.map { String(cString: $0) })
            })
        _ = al_sl_set_storage(store)
    }

    static var isLoggedIn: Bool { al_sl_is_logged_in() == 1 }

    private static func take(_ p: UnsafeMutablePointer<CChar>?) -> String? {
        guard let p else { return nil }
        defer { al_string_free(p) }
        return String(cString: p)
    }
    private static func obj(_ s: String?) -> [String: Any] {
        guard let d = s?.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }

    final class PromptBox { let f: (String) -> String?; init(_ f: @escaping (String) -> String?) { self.f = f } }
    final class ProgressBox { let f: (Double, String) -> Void; init(_ f: @escaping (Double, String) -> Void) { self.f = f } }

    /// Blocking. Call off main thread.
    static func login(email: String, password: String, prompt: @escaping (String) -> String?) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?, err: UnsafeMutablePointer<CChar>?
        let box = Unmanaged.passRetained(PromptBox(prompt)).toOpaque()
        defer { Unmanaged<PromptBox>.fromOpaque(box).release() }
        let rc = al_sl_login(email, password, "", { ctx, json in
            guard let ctx, let json else { return nil }
            let b = Unmanaged<PromptBox>.fromOpaque(ctx).takeUnretainedValue()
            return b.f(String(cString: json)).map { strdup($0) }
        }, box, &out, &err)
        let o = take(out), e = take(err)
        if rc != 0 { throw SetupError.msg(e ?? "فشل تسجيل الدخول") }
        return obj(o)
    }

    static func restoreSession(json: String) throws {
        var out: UnsafeMutablePointer<CChar>?, err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_restore_session(json, { _, _ in nil }, nil, &out, &err)
        _ = take(out); let e = take(err)
        if rc != 0 { throw SetupError.msg(e ?? "فشل استعادة الجلسة") }
    }

    /// Native validates cert/key/device/profile and returns a canonical payload JSON string.
    static func validateTransfer(json: String, profilePath: String) throws -> String {
        var out: UnsafeMutablePointer<CChar>?, err: UnsafeMutablePointer<CChar>?
        let rc = al_sl_validate_setup_transfer(json, profilePath, &out, &err)
        let result = take(out); _ = take(err)
        guard rc == 0, let result else { throw SetupError.msg("بيانات الربط الآمن غير صالحة") }
        return result
    }

    /// Blocking. Signs with the session and installs; the Rust side keeps bundle/data/keychain.
    static func install(ipaPath: String, pairingPath: String, progress: @escaping (Double, String) -> Void) throws -> [String: Any] {
        var out: UnsafeMutablePointer<CChar>?, err: UnsafeMutablePointer<CChar>?
        let box = Unmanaged.passRetained(ProgressBox(progress)).toOpaque()
        defer { Unmanaged<ProgressBox>.fromOpaque(box).release() }
        let rc = al_sl_install(pairingPath, ipaPath, "iPhone", { ctx, f, stage in
            guard let ctx else { return }
            let b = Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue()
            b.f(f, stage.map { String(cString: $0) } ?? "")
        }, nil, box, &out, &err)
        let o = take(out), e = take(err)
        if rc != 0 { throw SetupError.msg(e ?? "فشل التثبيت") }
        return obj(o)
    }
}
