import SwiftUI
import UIKit

@MainActor
final class SetupModel: ObservableObject {
    enum Phase { case checking, network, waitingPair, login, twoFactor, ready, installing, done, failed }

    @Published var phase: Phase = .checking
    @Published var progress: Double?
    @Published var detail: String?
    @Published var error: String?
    @Published var busy = false
    @Published var handoffEmail: String?
    private var handoffError: String?

    var title: String {
        switch phase {
        case .checking: return "نفحص الجهاز…"
        case .network: return "فعّل LocalDevVPN"
        case .waitingPair: return "بانتظار iSH"
        case .login: return "سجّل دخول Apple ID"
        case .twoFactor: return "رمز التحقق"
        case .ready: return "جاهز لتثبيت مرسى"
        case .installing: return "عم نثبّت مرسى"
        case .done: return "تم التثبيت ✓"
        case .failed: return "صار خطأ"
        }
    }
    var canCancel: Bool { phase == .installing && (progress ?? 0) < 0.3 }
    var buttonTitle: String {
        switch phase {
        case .checking: return "…"
        case .network: return "فعّلته، كمّل"
        case .waitingPair: return "تحقق من جديد"
        case .login: return busy ? "…" : "دخول"
        case .twoFactor: return "تأكيد"
        case .ready: return "ثبّت مرسى"
        case .installing: return "…"
        case .done: return "افتح مرسى"
        case .failed: return "جرّب مرة ثانية"
        }
    }

    private var pairingPath: String { Pairing.filePath }
    private var twoFactorReply: ((String?) -> Void)?

    func start() async {
        phase = .checking
        SideloadLite.configure()
        // iSH handoff (no password): restore Apple session if present
        do {
            let imported = try await Task.detached(priority: .userInitiated) {
                let handoff = try SessionStore.importHandoff()
                if !SideloadLite.isLoggedIn, let saved = SessionStore.get(SessionStore.sessionKey) {
                    try? SideloadLite.restoreSession(json: saved)
                }
                return handoff
            }.value
            handoffEmail = imported?.email
        } catch { handoffError = error.localizedDescription }
        advance()
    }

    private func advance() {
        error = handoffError; handoffError = nil; busy = false; progress = nil; detail = nil
        if !NetworkCheck.tunnelActive() { phase = .network; detail = "شغّل LocalDevVPN ثم ارجع هون"; return }
        if !Pairing.hasFile { phase = .waitingPair; detail = "بانتظار ملف الربط من iSH. شغّل أمر التثبيت بـ iSH ثم اضغط تحقق"; return }
        if !SideloadLite.isLoggedIn { phase = .login; return }
        phase = .ready
    }

    func primary() {
        switch phase {
        case .network: advance()
        case .waitingPair: advance()
        case .ready: install()
        case .failed: Task { await start() }
        case .done: openMirsa()
        default: break
        }
    }

    private func openMirsa() {
        if Self.openInstalled("com.alaa.mirsa") { return }
        if let u = URL(string: "mirsa-container://"), UIApplication.shared.canOpenURL(u) { UIApplication.shared.open(u) }
    }
    static func openInstalled(_ bid: String) -> Bool {
        guard let cls: AnyObject = NSClassFromString("LSApplicationWorkspace"),
              let ws = cls.perform(NSSelectorFromString("defaultWorkspace"))?.takeUnretainedValue() as? NSObject else { return false }
        let sel = NSSelectorFromString("openApplicationWithBundleID:")
        guard ws.responds(to: sel) else { return false }
        return ws.perform(sel, with: bid) != nil
    }
    func openLocalDevVPN() {
        if let u = URL(string: "localdevvpn://enable?scheme=mirsa") { UIApplication.shared.open(u) }
    }
    func openSettings() {
        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
    }
    func recheck() { advance() }
    private var installTask: Task<Void, Never>?
    func cancelDownload() {
        installTask?.cancel()
    }

    func login(email: String, password: String) {
        guard !email.isEmpty, !password.isEmpty else { return }
        busy = true; error = nil
        let box = self
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try SideloadLite.login(email: email, password: password) { json in
                let kind = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["kind"] as? String
                guard kind == nil || kind == "2fa" || kind == "two_factor" || kind == "twoFactor" else { return nil } // e.g. max_certs: never answered, login fails safely
                    DispatchQueue.main.async { box.phase = .twoFactor; box.busy = false; box.detail = "أدخل الرمز اللي وصلك" }
                    return box.waitTwoFactor()
                }
                DispatchQueue.main.async { box.advance() }
            } catch { DispatchQueue.main.async { box.fail(error) } }
        }
    }

    private let sema = DispatchSemaphore(value: 0)
    private var answer: String?
    nonisolated private func waitTwoFactor() -> String? {
        DispatchQueue.main.sync { self.answer = nil }
        sema.wait()
        return DispatchQueue.main.sync { self.answer }
    }
    func cancelTwoFactor() {
        guard phase == .twoFactor else { return }
        answer = nil; busy = false; phase = .login; error = "تم إلغاء التحقق"; sema.signal()
    }
    func answerTwoFactor(_ c: String) {
        guard !c.isEmpty else { return }
        answer = "code:" + c; busy = true; phase = .login; sema.signal()
    }

    private func install() {
        phase = .installing; busy = true; error = nil; progress = 0
        UIApplication.shared.isIdleTimerDisabled = true
        let path = pairingPath
        let box = self
        installTask = Task.detached {
            do {
                let ipa = try await ReleaseDownloader.fetchLatest { f, s in
                    DispatchQueue.main.async { box.progress = f * 0.3; box.detail = s }
                }
                defer { try? FileManager.default.removeItem(atPath: ipa) }
                try Task.checkCancellation()
                _ = try SideloadLite.install(ipaPath: ipa, pairingPath: path) { f, s in
                    DispatchQueue.main.async { box.progress = 0.3 + f * 0.7; box.detail = s }
                }
                await MainActor.run { UIApplication.shared.isIdleTimerDisabled = false; box.phase = .done; box.busy = false; box.progress = 1; box.detail = nil }
            } catch is CancellationError { await MainActor.run { box.cancelled() } }
            catch let e as URLError where e.code == .cancelled { await MainActor.run { box.cancelled() } }
            catch { await MainActor.run { box.fail(error) } }
        }
    }

    private func cancelled() {
        UIApplication.shared.isIdleTimerDisabled = false
        busy = false; progress = nil; detail = nil; phase = .ready
    }

    func fail(_ e: Error) {
        UIApplication.shared.isIdleTimerDisabled = false
        busy = false; progress = nil; phase = phase == .installing ? .failed : (phase == .checking ? .failed : phase)
        error = e.localizedDescription
    }
}
