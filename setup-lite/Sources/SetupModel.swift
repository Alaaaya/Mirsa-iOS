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

    private var refreshing = false
    func start() async {
        guard phase != .installing, activeAttempt == nil, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        phase = .checking
        SideloadLite.configure()
        // iSH handoff (no password): restore Apple session if present
        do {
            let imported = try await Task.detached(priority: .userInitiated) {
                try SecureTransfer.refresh(startup: true)
                let handoff = try SessionStore.importHandoff()
                if !SideloadLite.isLoggedIn, let saved = SessionStore.get(SessionStore.sessionKey) {
                    try? SideloadLite.restoreSession(json: saved)
                }
                return handoff
            }.value
            handoffEmail = SecureTransfer.email ?? imported?.email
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
        guard !refreshing else { return }
        switch phase {
        case .network, .waitingPair: recheck()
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
    func recheck() {
        guard phase != .installing, phase != .done, activeAttempt == nil, !busy, !refreshing else { return }
        refreshing = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try SecureTransfer.refresh() }.value
                handoffEmail = SecureTransfer.email ?? handoffEmail
            } catch { handoffError = error.localizedDescription }
            refreshing = false
            advance()
        }
    }
    private var installTask: Task<Void, Never>?
    func cancelDownload() {
        installTask?.cancel()
    }

    /// One-shot reply channel for a single 2FA prompt.
    final class PromptChannel: @unchecked Sendable {
        private let cond = NSCondition()
        private var reply: String?
        private var done = false
        func send(_ r: String?) { cond.lock(); if !done { reply = r; done = true; cond.broadcast() }; cond.unlock() }
        func wait() -> String? { cond.lock(); while !done { cond.wait() }; let r = reply; cond.unlock(); return r }
    }
    private var activeAttempt: UUID?
    private var channel: PromptChannel?

    func login(email: String, password: String) {
        guard !email.isEmpty, !password.isEmpty, activeAttempt == nil, !refreshing else { return }
        let attempt = UUID()
        activeAttempt = attempt; busy = true; error = nil
        let box = self
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try SideloadLite.login(email: email, password: password) { json in
                    let kind = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["kind"] as? String
                    guard kind == nil || kind == "two_factor" else { return nil } // max_certs etc: never answered
                    let ch = PromptChannel()
                    var accepted = false
                    // Reply state is installed on the main actor BEFORE the 2FA UI is exposed.
                    DispatchQueue.main.sync {
                        MainActor.assumeIsolated {
                            guard box.activeAttempt == attempt else { return }
                            box.channel = ch; box.phase = .twoFactor; box.busy = false; box.detail = "أدخل الرمز اللي وصلك"
                            accepted = true
                        }
                    }
                    guard accepted else { return nil }
                    return ch.wait()
                }
                DispatchQueue.main.async { MainActor.assumeIsolated { box.finishLogin(attempt, nil) } }
            } catch { DispatchQueue.main.async { MainActor.assumeIsolated { box.finishLogin(attempt, error) } } }
        }
    }

    private func finishLogin(_ attempt: UUID, _ e: Error?) {
        guard activeAttempt == attempt else { return } // stale completion
        activeAttempt = nil; channel = nil
        if let e { fail(e) } else { advance() }
    }

    /// Sends nil to the waiting worker; busy stays true until that worker exits.
    func cancelTwoFactor() {
        guard phase == .twoFactor, let ch = channel else { return }
        channel = nil; busy = true; phase = .login; error = "تم إلغاء التحقق"
        ch.send(nil)
    }
    func answerTwoFactor(_ c: String) {
        guard !c.isEmpty, phase == .twoFactor, let ch = channel else { return }
        channel = nil; busy = true; phase = .login
        ch.send("code:" + c)
    }

    private func install() {
        phase = .installing; busy = true; error = nil; progress = 0
        UIApplication.shared.isIdleTimerDisabled = true
        let box = self
        installTask = Task.detached {
            do {
                let path = try SecureTransfer.beginInstall()
                defer { SecureTransfer.endInstall() }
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
