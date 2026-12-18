import Foundation
import SwiftUI
import UIKit

/// Shared operation lifetime is independent of the project view's navigation.
@MainActor
final class PersonalSigningOperation: ObservableObject {
    static let shared = PersonalSigningOperation()
    enum Stage: String {
        case preparing, signing, packaging, uploading, serving, connecting, installing, handedOff, completed, failed
        var order: Int {
            switch self {
            case .preparing: return 0
            case .signing: return 1
            case .packaging: return 2
            case .uploading, .serving: return 3
            case .connecting: return 4
            case .installing: return 5
            case .handedOff, .completed, .failed: return 6
            }
        }
    }
    struct State {
        let id: UUID
        let projectID: UUID
        /// Immutable choice actually passed to OTA for this attempt, not the current UI draft.
        let requestedTranslateToArabic: Bool
        /// Linked-device plan for this attempt (patch #10), if any. Immutable
        /// like requestedTranslateToArabic: the steps sheet shows this
        /// attempt's plan, never the current UI draft.
        let linkedPlan: LinkedDeviceNotifications.Plan?
        init(id: UUID, projectID: UUID, selectedTweakIDs: [UUID] = [], requestedTranslateToArabic: Bool = false,
             linkedPlan: LinkedDeviceNotifications.Plan? = nil) {
            self.id = id
            self.projectID = projectID
            self.selectedTweakIDs = selectedTweakIDs
            self.requestedTranslateToArabic = requestedTranslateToArabic
            self.linkedPlan = linkedPlan
        }
        /// Captured before signing, never refreshed when a result is consumed later.
        var projectMutationTicket: PersonalProjectMutationFence.Ticket?
        var selectedTweakIDs: [UUID] = []
        var stage: Stage = .preparing
        var fraction: Double?
        var completedUnits: UInt64 = 0
        var totalUnits: UInt64 = 0
        /// Latest live translation progress during .preparing, if any.
        var translation: RuntimeTranslationProgress?
        /// Set only when the local route was tried/skipped and upload was used instead.
        var fallbackReason: OTAUploadReason?
        /// Overall weighted work completion, not a prediction of elapsed time.
        /// Within a stage use measured units/bytes only. A pending installer never reaches 100%.
        /// Preparation spans 0→30% (patch #7): it holds the ~60s scan plus
        /// the dictionary refresh and the Gemini attempt, so the bar used
        /// to pin at 10% for the whole preparation and only move once
        /// signing started. Signing keeps 30→65%, packaging 65→75% and
        /// uploading 75→95% as before.
        var overallFraction: Double {
            let measured = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } ?? 0
            switch stage {
            case .preparing: return measured * 0.30
            case .signing: return 0.30 + measured * 0.35
            case .packaging: return 0.65 + measured * 0.10
            case .uploading: return 0.75 + measured * 0.20
            case .serving: return 0.95
            case .connecting: return 0.95
            case .installing: return 0.97 + min(0.99, measured) * 0.02
            case .handedOff: return 0.99
            case .completed: return 1
            case .failed: return 0
            }
        }
        var running = true
        var backgroundExpired = false
        var stoppedByUser = false
        /// Real events only, appended as the operation actually moves. Shown by the install log screen.
        struct LogLine: Identifiable, Equatable {
            let id = UUID()
            let time: Date
            let level: String
            let source: String
            let text: String
        }
        let startedAt = Date()
        var stageStartedAt = Date()
        private var receivedWorkEvent = false
        var log: [LogLine] = [LogLine(time: Date(), level: "I", source: "System", text: PersonalSigningLabels.stage(.preparing))]
        mutating func addLog(_ source: String, _ text: String, level: String = "I") {
            log.append(LogLine(time: Date(), level: level, source: source, text: text))
            if log.count > 400 { log.removeFirst(log.count - 400) }
        }
        static func source(for stage: Stage) -> String {
            switch stage {
            case .preparing, .connecting, .handedOff, .completed, .failed: return "System"
            case .signing, .packaging: return "Signer"
            case .uploading, .serving, .installing: return "Installer"
            }
        }
        /// Set only by this attempt after the signed IPA is retained, never a previous export.
        var signedArchive: URL?
        var result: PersonalCertificateSigner.Result?
        var error: String?
        var collisionNames: [String] = []
        // OTA has no installation-completion callback. Once handed off, the
        // local operation is over, not an indefinitely running 99% progress bar.
        var showsInlineProgress: Bool { running }
        var shouldPresentResultAlert: Bool { !running && stage != .handedOff }

        /// Main-actor callbacks can be enqueued out of order. Do not regress a
        /// measured stage or republish unchanged progress on every backend tick.
        @discardableResult
        mutating func apply(_ event: PersonalSigningEvent) -> Bool {
            // Diagnostic-only events must not be discarded as unchanged progress,
            // regress the stage, or reset measured bundle/byte counters.
            if let line = event.diagnosticLine {
                addLog("Diagnostics", line, level: "I")
                return true
            }
            guard running, event.stage.order >= stage.order else { return false }
            let firstWorkEvent = !receivedWorkEvent
            if firstWorkEvent {
                stageStartedAt = event.occurredAt
                receivedWorkEvent = true
            }
            let sameStage = stage == event.stage
            let nextFraction: Double?
            if sameStage, let current = fraction {
                nextFraction = max(current, event.fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } ?? current)
            } else { nextFraction = event.fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } }
            let nextCompleted = sameStage ? max(completedUnits, event.completed) : event.completed
            let nextReason = event.fallbackReason ?? fallbackReason
            // Translation progress lives only during .preparing; leaving the
            // stage clears it so the progress view never shows stale counts.
            let nextTranslation: RuntimeTranslationProgress? = event.stage == .preparing ? (event.translation ?? translation) : nil
            guard firstWorkEvent || stage != event.stage || fraction != nextFraction || nextReason != fallbackReason ||
                    completedUnits != nextCompleted || totalUnits != event.total ||
                    translation != nextTranslation else { return false }
            if stage != event.stage {
                let took = String(format: "%.1fs", max(0, event.occurredAt.timeIntervalSince(stageStartedAt)))
                addLog(Self.source(for: stage), PersonalSigningLabels.stage(stage) + " (" + took + ")")
                stageStartedAt = max(stageStartedAt, event.occurredAt)
                addLog(Self.source(for: event.stage), PersonalSigningLabels.stage(event.stage))
            } else if event.stage == .signing, event.total > 0, nextCompleted != completedUnits {
                addLog("Signer", personalText("Signed bundles", "الحزم الموقّعة") + " \(nextCompleted)/\(event.total)")
            }
            // Live Arabic translation progress: one log line per count
            // change (refresh page / Gemini group), so the log shows real
            // numbers instead of sitting on "Preparing" for minutes.
            if event.stage == .preparing, let update = event.translation, translation != update {
                addLog("Translator", PersonalSigningLabels.translationProgress(update))
            }
            if nextReason != fallbackReason, let nextReason {
                // Neutral wording on purpose: the reason is shown whether
                // the flow falls back to upload or (prompt already shown)
                // ends here without a second installer prompt.
                addLog("Installer", personalText("Local install unavailable. ", "التثبيت المحلي مو متاح. ") + personalText(nextReason.english, nextReason.arabic), level: "W")
            }
            stage = event.stage; fraction = nextFraction; fallbackReason = nextReason
            completedUnits = nextCompleted; totalUnits = event.total; translation = nextTranslation
            return true
        }
    }
    @Published private(set) var state: State?
    init(initialState: State? = nil, control: PersonalSigningControl? = nil) {
        state = initialState; self.control = control
    }
    #if DEBUG
    /// Hosted regression seam after real signing/retention, before the next real OTA checkpoint.
    /// Never supplies events, results, archives, or installer responses.
    var didRetainArchiveForTesting: (() -> Void)?
    #endif
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    private var control: PersonalSigningControl?
    private var activityID: String?
    var running: Bool { state?.running == true }
    /// Cooperative stop requested from the install log screen; takes effect at the next checkpoint.
    func stop() {
        guard state?.running == true, state?.stoppedByUser == false else { return }
        state?.stoppedByUser = true
        state?.addLog("System", personalText("Stop requested. Waiting for the next safe checkpoint.", "طُلب الإيقاف. بانتظار نقطة التوقّف الآمنة التالية."), level: "W")
        control?.cancelByUser()
    }

    func start(projectID: UUID, title: String, input: URL, material: PersonalIdentityVault.Material?,
               pairingPath: String, options: PersonalProjectOptions, selectedTweakIDs: [UUID] = [],
               linkedPlan: LinkedDeviceNotifications.Plan? = nil,
               certificateSlotID: String? = nil, pendingImport: PendingImport? = nil,
               importStore: AppsStore? = nil,
               selectionRequired: (() -> Void)? = nil) {
        guard !running else { return }
        let ownership = PortableBackup43Ownership.shared
        let mutation: PortableBackup43Ownership.MutationLease
        let fence = PersonalProjectMutationFence.shared
        var projectLease: PersonalProjectMutationFence.Lease?
        var projectTicket: PersonalProjectMutationFence.Ticket?
        do {
            // App-store pending imports have their own root ownership protocol.
            // A personal project must be registered, open and not archived.
            if pendingImport == nil {
                let ticket = try PersonalAppsLibrary.shared.mutationTicket(for: projectID)
                projectTicket = ticket
                projectLease = try fence.begin(ticket)
            }
            mutation = try ownership.beginMutation()
        } catch {
            if let projectLease { fence.end(projectLease) }
            var failed = State(id: options.attemptID, projectID: projectID, selectedTweakIDs: selectedTweakIDs,
                               requestedTranslateToArabic: options.translateToArabic, linkedPlan: linkedPlan)
            failed.running = false
            failed.stage = .failed
            failed.error = error.localizedDescription
            failed.addLog("System", error.localizedDescription, level: "E")
            state = failed
            return
        }
        if let previous = state?.result?.url {
            MirsaManagedTmp.end(previous.deletingLastPathComponent())
        }
        importStore?.busy = personalText("Signing with certificate", "عم نوقّع بالشهادة")
        let id = options.attemptID
        let control = PersonalSigningControl()
        self.control = control
        lastActivityStage = nil
        state = State(id: id, projectID: projectID, selectedTweakIDs: selectedTweakIDs, requestedTranslateToArabic: options.translateToArabic, linkedPlan: linkedPlan)
        state?.projectMutationTicket = projectTicket
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        state?.addLog("System", "Mirsa " + version + " (" + build + ")")
        state?.addLog("Signer", "Arabic translation requested: " + (options.translateToArabic ? "ON" : "OFF"))
        if let linkedPlan { state?.addLog("Signer", "Linked-device copy: " + linkedPlan.linkedBundleID + " (" + linkedPlan.linkedName + ")") }
        let operation = MirsaOperationProgress.shared.begin(appID: projectID.uuidString, phase: .preparing)
        MirsaOperationProgress.shared.update(operation, phase: .preparing, fraction: 0)
        activityID = MirsaInstallActivity.shared.begin(title: title, phase: .preparing)
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Mirsa signing and installation") { [weak self] in
            // UIKit invokes this handler on the main thread. End the grant
            // before the expiration handler returns, not in a later queued task.
            MainActor.assumeIsolated { self?.expire(id: id) }
        }
        // Deliberately NOT attached to SwiftUI .task; leaving the screen cannot cancel it.
        Task {
            defer {
                ownership.endMutation(mutation)
                if let projectLease { fence.end(projectLease) }
            }
            defer { importStore?.busy = nil }
            do {
                do {
                    var resolvedMaterial = material
                    var resolvedSlot = certificateSlotID
                    if resolvedMaterial == nil {
                        let identity = try await CertificateInstall.resolve()
                        try control.checkpoint()
                        try Task.checkCancellation()
                        guard let identity else {
                            self.state?.running = false
                            MirsaOperationProgress.shared.finish(operation)
                            self.finishActivity(success: false)
                            self.endBackgroundTime()
                            self.control = nil
                            selectionRequired?()
                            return
                        }
                        resolvedMaterial = identity.material
                        resolvedSlot = identity.id
                    }
                    _ = try await CertificateOTA.install(source: input, sourceIsArchive: true, control: control, material: resolvedMaterial, options: options, projectID: pendingImport == nil ? projectID : nil,
                        signingProgress: { event in self.receive(event, id: id, operation: operation) },
                        retainedArchive: { url in
                            guard self.state?.id == id else { return }
                            self.state?.signedArchive = url
                            #if DEBUG
                            self.didRetainArchiveForTesting?()
                            #endif
                        }, certificateSlotID: resolvedSlot,
                        autoUpdateSourceBundleID: pendingImport?.sourceBundleID ?? pendingImport?.bundleID,
                        autoUpdatePendingImport: pendingImport)
                    if let current = self.state {
                        var done = current
                        done.addLog(State.source(for: done.stage), PersonalSigningLabels.stage(done.stage) + " (" + String(format: "%.1fs", Date().timeIntervalSince(done.stageStartedAt)) + ")")
                        done.addLog("System", PersonalSigningLabels.stage(.handedOff) + " (" + String(format: "%.1fs", Date().timeIntervalSince(done.startedAt)) + ")")
                        self.state = done
                    }
                    self.state?.running = false
                    self.state?.stage = .handedOff
                    self.state?.error = nil
                    if let activityID = self.activityID, MirsaInstallActivity.shared.operationID == activityID {
                        MirsaInstallActivity.shared.handoffToInstaller()
                    }
                    self.activityID = nil
                    MirsaOperationProgress.shared.finish(operation)
                    self.endBackgroundTime()
                    self.control = nil
                    return
                }
            } catch {
                guard self.state?.id == id else { return }
                let stopped = self.state?.stoppedByUser == true
                let reason = stopped ? personalText("Stopped.", "تم الإيقاف.") : error.localizedDescription
                self.state?.addLog("System", reason, level: "E")
                self.state?.stage = .failed
                self.state?.fraction = nil
                self.state?.error = reason
                self.state?.collisionNames = (!stopped && error is SigningCollisionError) ? ((error as? SigningCollisionError)?.names ?? []) : []
                self.state?.running = false
                self.finishActivity(success: false)
                MirsaCompletionFeedback.shared.finish(operationID: operation, outcome: MirsaCompletionFeedback.outcome(for: error))
            }
            MirsaOperationProgress.shared.finish(operation)
            self.endBackgroundTime()
            self.control = nil
        }
    }

    /// Shared reducer for real backend events and hosted signer regression tests.
    @discardableResult
    func record(_ event: PersonalSigningEvent, id: UUID) -> Bool {
        guard var next = state, next.id == id, next.apply(event) else { return false }
        state = next
        return true
    }

    private func receive(_ event: PersonalSigningEvent, id: UUID, operation: UUID) {
        guard record(event, id: id), let next = state else { return }
        guard event.diagnosticLine == nil else { return }
        let phase: MirsaOperationProgress.Phase
        let activity: MirsaInstallActivity.Phase
        switch event.stage {
        case .signing: phase = .signing; activity = .signing
        case .uploading, .serving, .installing, .connecting, .handedOff: phase = .installing; activity = .installing
        default: phase = .preparing; activity = .preparing
        }
        MirsaOperationProgress.shared.update(operation, phase: phase, fraction: next.overallFraction, stageLabel: PersonalSigningLabels.stage(next.stage))
        // Do not overwrite another download's activity if that operation replaced ours.
        guard let activityID, MirsaInstallActivity.shared.operationID == activityID else { return }
        // Reset percentage only at a real stage transition.
        if lastActivityStage != event.stage {
            lastActivityStage = event.stage
            MirsaInstallActivity.shared.setPhase(activity)
        }
        MirsaInstallActivity.shared.updateProgress(next.overallFraction)
    }
    private func finishActivity(success: Bool) {
        if let activityID, MirsaInstallActivity.shared.operationID == activityID {
            MirsaInstallActivity.shared.finish(success: success)
        }
        activityID = nil
    }
    private var lastActivityStage: Stage?
    private func expire(id: UUID) {
        guard state?.id == id, running else { return }
        control?.cancel()
        state?.backgroundExpired = true
        // No promise of unlimited execution. Current blocking install may settle only
        // after foregrounding; we never announce failure/success before its actual result.
        endBackgroundTime()
    }
    private func endBackgroundTime() {
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
    }
}

struct PersonalSigningEvent {
    static func installation(_ fraction: Double, stage: String) -> PersonalSigningEvent? {
        guard stage == "Installing", fraction.isFinite else { return nil }
        return PersonalSigningEvent(stage: .installing, fraction: min(0.99, max(0, fraction)))
    }
    static func signing(completed: UInt64, total: UInt64) -> PersonalSigningEvent {
        PersonalSigningEvent(stage: .signing, fraction: total > 0 ? min(1, Double(completed) / Double(total)) : nil,
                             completed: completed, total: total)
    }
    let stage: PersonalSigningOperation.Stage
    var diagnosticLine: String? = nil
    var fraction: Double? = nil
    var completed: UInt64 = 0
    var total: UInt64 = 0
    var fallbackReason: OTAUploadReason? = nil
    /// Live translation progress, only for .preparing events.
    var translation: RuntimeTranslationProgress? = nil
    /// Producer time, captured before a MainActor hop, not notification delivery time.
    var occurredAt = Date()
}
/// Shared only for cooperative cancellation checks, never secrets or file paths.
final class PersonalSigningControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var byUser = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    /// User pressed Stop: the checkpoint error must say so, not "background time ended". (#53, audit b-16)
    func cancelByUser() { lock.lock(); cancelled = true; byUser = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func checkpoint() throws {
        lock.lock(); let wasCancelled = cancelled; let user = byUser; lock.unlock()
        if wasCancelled { throw SideloadError.message(user ? "تم الإيقاف." : "انتهى وقت الخلفية. افتح Mirsa وجرّب التوقيع من جديد.") }
    }
}

struct PersonalSigningProgressView: View {
    let state: PersonalSigningOperation.State
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: state.stage == .installing ? "iphone.and.arrow.forward" : "signature")
                Text(label).fontWeight(.semibold)
                Spacer()
                Text("\(Int(state.overallFraction * 100))%").monospacedDigit().fontWeight(.bold)
            }
            MirsaLiquidProgress(value: state.overallFraction, diameter: 88)
                .accessibilityValue("\(Int(state.overallFraction * 100))%")
            Text(PersonalSigningLabels.weighted).font(.caption2).foregroundStyle(.secondary)
            if state.stage == .signing, state.totalUnits > 0 {
                Text(personalText("Signed bundles", "الحزم الموقّعة") + " \(state.completedUnits)/\(state.totalUnits)").font(.caption).foregroundStyle(.secondary)
            }
            if state.stage == .preparing, let t = state.translation, t.textsFound > 0 {
                Text(PersonalSigningLabels.translationProgress(t)).font(.caption).foregroundStyle(.secondary)
            }
            if let reason = state.fallbackReason {
                Text(personalText("Local install unavailable. ", "التثبيت المحلي مو متاح. ") + personalText(reason.english, reason.arabic))
                    .font(.caption).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("personalSigningFallbackReason")
            }
            if state.backgroundExpired {
                Text(personalText("Background time ended. Keep Mirsa open to see the result.",
                    "خلص وقت الخلفية. افتح Mirsa لتشوف النتيجة.")).font(.caption).foregroundStyle(.orange)
            }
        }.accessibilityIdentifier("personalSigningProgress")
    }
    private var label: String { PersonalSigningLabels.stage(state.stage) }
}

/// Explicit translations keep the new progress surface available in all four app languages.
enum PersonalSigningLabels {
    static func text(_ en: String, _ ar: String, _ ckb: String, _ kmr: String, de: String? = nil, language: AppLanguage = AppLanguageStore.snapshot) -> String {
        switch language {
        case .english: return en
        case .german: return de ?? MirsaTr.deByEnglish[en] ?? en
        case .arabic: return ar
        case .sorani: return ckb
        case .kurmanji: return kmr
        }
    }
    static var weighted: String { text("Overall stage progress; measured units/bytes when available", "تقدّم المراحل الإجمالي؛ حسب الحزم أو البايتات لما تتوفر", "پێشکەوتنی گشتی قۆناغەکان؛ بە یەکە یان بایت کاتێک بەردەستە", "Pêşveçûna giştî ya qonaxan; bi yekeyan an baytan dema berdest bin") }
    /// Live translation progress line: phase + translated/total + still
    /// queued (OTA). Numbers are Western digits, like the signed-bundles line.
    static func translationProgress(_ p: RuntimeTranslationProgress, language: AppLanguage = AppLanguageStore.snapshot) -> String {
        let phase: String
        switch p.phase {
        case .scanning: phase = text("Scanning texts", "فحص النصوص", "پشکنینی دەقەکان", "Nivîsan kontrol dike", language: language)
        case .refreshing: phase = text("Fetching dictionary", "جلب القاموس", "وەرگرتنی فەرهەنگ", "Ferheng tê wergirtin", language: language)
        case .translating: phase = text("Translating with Gemini", "ترجمة بجيميني", "وەرگێڕان بە Gemini", "Bi Gemini tê wergerandin", language: language)
        case .done: phase = text("Translation ready", "التعريب جاهز", "وەرگێڕان ئامادەیە", "Werger amade ye", language: language)
        }
        // During the scan nothing is translated yet, so "0/N translated"
        // would sit on the log for a minute. Show how many texts were
        // found so far instead. On the final line, say WHY the fast
        // Gemini attempt stopped early, when it did: the user sees the
        // rest arrives OTA, and whether Gemini's daily quota ran out.
        if p.phase == .scanning {
            return phase + " — " + text("\(p.textsFound) texts found",
                                         "\(p.textsFound) نص انلقت",
                                         "\(p.textsFound) دەق دۆزرایەوە",
                                         "\(p.textsFound) nivîs hatin dîtin",
                                         de: "\(p.textsFound) Texte gefunden", language: language)
        }
        var line = phase + " — " + text("\(p.translated)/\(p.textsFound) translated, \(p.pending) queued",
                                     "\(p.translated)/\(p.textsFound) مترجمة، \(p.pending) بالطابور",
                                     "\(p.translated)/\(p.textsFound) وەرگێڕدراو، \(p.pending) لە ڕیز",
                                     "\(p.translated)/\(p.textsFound) hatine wergerandin, \(p.pending) di rêzê de",
                                     de: "\(p.translated)/\(p.textsFound) übersetzt, \(p.pending) in Warteschlange", language: language)
        if p.phase == .done, let reason = p.deferredReason {
            let why: String
            switch reason {
            case "provider_429":
                why = text("Gemini daily quota exhausted — the rest arrives online",
                           "حصة جيميني اليومية خلصت — الباقي بيوصل أونلاين",
                           "پشکى ڕۆژانەی Gemini تەواو بوو — ئەوانی تر بە ئۆنلاین دێن",
                           "Kotaya rojane ya Gemini qediya — yên mayî bi online tên",
                           language: language)
            case "provider_503", "provider_empty":
                why = text("Gemini unavailable this time — the rest arrives online",
                           "جيميني مو متاح هلأ — الباقي بيوصل أونلاين",
                           "Gemini ئەمجارە بەردەست نییە — ئەوانی تر بە ئۆنلاین دێن",
                           "Gemini vê carê ne berdest e — yên mayî bi online tên",
                           language: language)
            case "provider_throttled":
                why = text("Translation busy — the rest arrives online",
                           "الترجمة مشغولة — الباقي بيوصل أونلاين",
                           "وەرگێڕان سەرقاڵە — ئەوانی تر بە ئۆنلاین دێن",
                           "Werger mijûl e — yên mayî bi online tên",
                           language: language)
            default:
                why = text("the rest arrives online",
                           "الباقي بيوصل أونلاين",
                           "ئەوانی تر بە ئۆنلاین دێن",
                           "yên mayî bi online tên",
                           language: language)
            }
            line += " (" + why + ")"
        }
        return line
    }
    static func stage(_ stage: PersonalSigningOperation.Stage, language: AppLanguage = AppLanguageStore.snapshot) -> String {
        switch stage {
        case .preparing: return text("Preparing", "تجهيز", "ئامادەکردن", "Amadekirin", language: language)
        case .signing: return text("Signing", "توقيع", "واژۆکردن", "Îmzekirin", language: language)
        case .packaging: return text("Archiving signed IPA", "ضغط الـ IPA الموقّع", "ئەرشیفکردنی IPAی واژۆکراو", "Arşîvkirina IPA ya îmzekirî", language: language)
        case .uploading: return text("Uploading signed IPA", "رفع الـ IPA الموقّع", "بارکردنی IPAی واژۆکراو", "Barkirina IPA ya îmzekirî", language: language)
        case .serving: return text("Serving signed IPA from this device", "تقديم الـ IPA الموقّع من هالجهاز", "پێشکەشکردنی IPAی واژۆکراو لەم ئامێرە", "Pêşkêşkirina IPA ya îmzekirî ji vê cihazê", language: language)
        case .connecting: return text("Opening iOS installer", "فتح مثبّت iOS", "کردنەوەی دامەزرێنەری iOS", "Vekirina sazkera iOS", language: language)
        case .installing: return text("Installing", "تثبيت", "دامەزراندن", "Sazkirin", language: language)
        case .handedOff: return text("Waiting for system installation", "في انتظار تثبيت النظام", "چاوەڕێی دامەزراندنی سیستەم", "Li benda sazkirina pergalê", language: language)
        case .completed: return text("Installation confirmed", "تم تأكيد التثبيت", "دامەزراندن پشتڕاست کرایەوە", "Sazkirin hate piştrastkirin", language: language)
        case .failed: return text("Not completed", "ما اكتملت العملية", "تەواو نەبوو", "Temam nebû", language: language)
        }
    }
}
