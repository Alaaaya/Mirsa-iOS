import Foundation
import UIKit
import Security
import Network

enum MirsaInstallMode {
    static let key = "mirsa.install.mode"
    static var ownCertificate: Bool { UserDefaults.standard.string(forKey: key) == "certificate" }
}
/// Bounds each fallback phase independently, without waiting for a stuck child task.
/// Logs contain phase/counters only, never tokens, signed URLs or response bodies.
@MainActor final class OTAUploadWatchdog<T> {
    private var continuation: CheckedContinuation<T, Error>?
    private var worker: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var finished = false
    private var lastActivity = ProcessInfo.processInfo.systemUptime
    private let started = ProcessInfo.processInfo.systemUptime

    private func finish(_ result: Result<T, Error>) {
        guard !finished else { return }
        finished = true
        let c = continuation; continuation = nil
        worker?.cancel(); timer?.cancel()
        worker = nil; timer = nil
        c?.resume(with: result)
    }
    static func run(phase: String, idleTimeout: TimeInterval = 45, tick: TimeInterval = 5,
                    diagnostic: @escaping (String) -> Void,
                    operation: @escaping (@escaping () -> Void) async throws -> T) async throws -> T {
        let box = OTAUploadWatchdog<T>()
        let waitForResult: @MainActor () async throws -> T = {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
                box.continuation = c
                diagnostic("[mirsa-time] ota upload-" + phase + " begin idle-limit=" + String(Int(idleTimeout)) + "s")
                box.worker = Task<Void, Never> { @MainActor in
                    do {
                        let value = try await operation {
                            Task { @MainActor in box.lastActivity = ProcessInfo.processInfo.systemUptime }
                        }
                        guard !box.finished else { return }
                        diagnostic("[mirsa-time] ota upload-" + phase + " complete")
                        box.finish(.success(value))
                    } catch {
                        guard !box.finished else { return }
                        let e = error as NSError
                        var detail = " domain=" + e.domain + " code=" + String(e.code)
                        if case OTAChunkError.server(let status) = error { detail += " http-status=" + String(status) }
                        diagnostic("[mirsa-time] ota upload-" + phase + " failed" + detail)
                        box.finish(.failure(error))
                    }
                }
                box.timer = Task<Void, Never> { @MainActor in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: UInt64(tick * 1e9)) } catch { return }
                        guard !box.finished else { return }
                        let now = ProcessInfo.processInfo.systemUptime
                        let idle = now - box.lastActivity
                        let elapsedSeconds: String = String(Int(now - box.started))
                        let idleSeconds: String = String(Int(idle))
                        let waiting: String = "[mirsa-time] ota upload-" + phase + " waiting elapsed=" + elapsedSeconds
                        diagnostic(waiting + "s idle=" + idleSeconds + "s")
                        if idle >= idleTimeout {
                            diagnostic("[mirsa-time] ota upload-" + phase + " timeout domain=NSURLErrorDomain code=-1001")
                            let message = String(format: personalText("Upload stalled during %@. No progress for 45 seconds. Try again.",
                                "توقف الرفع بمرحلة %@. ما صار تقدم خلال 45 ثانية. جرب مرة تانية."), phase)
                            box.finish(.failure(NSError(domain: NSURLErrorDomain, code: URLError.timedOut.rawValue,
                                userInfo: [NSLocalizedDescriptionKey: message])))
                            return
                        }
                    }
                }
            }
        }
        let cancelWait: @Sendable () -> Void = {
            Task { @MainActor in box.finish(.failure(CancellationError())) }
        }
        return try await withTaskCancellationHandler(operation: waitForResult, onCancel: cancelWait)
    }
}

final class OTANoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
/// Why the last install used the upload path instead of local serving (nil = local or not attempted).
@MainActor enum OTARouteLog { static var last: OTAUploadReason?; static var active: LocalOTAServer? }
@MainActor enum CertificateOTA {
    /// Dedicated trusted HTTPS proxy that serves the local-manifest as proper XML. nil until the stable URL is
    /// provided; never the remote upload endpoint. While nil the local route falls back to upload.
    static let localManifestEndpoint: URL? = URL(string: "https://mirsa-app.mooo.com/local-manifest.plist")
    static let endpoint = URL(string: WebBackendConfig.defaultProject + "/functions/v1/certificate-ota")!

    /// Archive callers retain ownership. Only app-folder callers need a new pack.
    /// Actual archive parsing and signature/profile validation remain in the signer.
    nonisolated static func prepareSigningInput(source: URL, sourceIsArchive: Bool, stage: URL,
                                                control: PersonalSigningControl) throws -> URL {
        try control.checkpoint()
        if sourceIsArchive {
            try RuntimeOriginalIPA.diagnosticSpan("prepare-read-source-ipa-validation") { try CertificateInstall.validateIPA(source) }
            RuntimeOriginalIPA.diagnosticLine("[mirsa-time] prepare-source-copy=none archive-reused-directly")
            return source
        }
        let app = stage.appendingPathComponent("Payload/Mirsa.app", isDirectory: true)
        let input = stage.appendingPathComponent("input.ipa")
        try RuntimeOriginalIPA.diagnosticSpan("prepare-copy-source-app") { try FileManager.default.copyItem(at: source, to: app) }
        try control.checkpoint()
        try IPAEditorService.run("pack", input: stage, output: input)
        return input
    }
    nonisolated static func signedMetadata(_ signed: PersonalCertificateSigner.Result) throws -> Data {
        guard let bytes = signed.signedInfoPlist, bytes.count <= 2 * 1024 * 1024,
              let info = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty,
              let version = info["CFBundleVersion"] as? String, !version.isEmpty else {
            throw SideloadError.message("Signed app metadata is invalid.")
        }
        return bytes
    }
    @discardableResult
    static func install(source: URL, sourceIsArchive: Bool = false, control: PersonalSigningControl = PersonalSigningControl(), material explicitMaterial: PersonalIdentityVault.Material? = nil, options explicitOptions: PersonalProjectOptions? = nil, projectID: UUID? = nil, progress: ((Double) -> Void)? = nil, signingProgress: ((PersonalSigningEvent) -> Void)? = nil, retainedArchive: ((URL) -> Void)? = nil, certificateSlotID: String? = nil, autoUpdateSourceBundleID: String? = nil, autoUpdatePendingImport: PendingImport? = nil) async throws -> PersonalProfileVerification {
        let eventRelay = MirsaSigningEventRelay62 { event in signingProgress?(event) }
        defer { eventRelay.finish() }
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }

        try control.checkpoint()
        try Task.checkCancellation()
        signingProgress?(PersonalSigningEvent(stage: .preparing))
        let selectedMaterial: PersonalIdentityVault.Material
        let selectedSlotID: String?
        if let explicitMaterial {
            selectedMaterial = explicitMaterial
            selectedSlotID = CertificateAutoUpdateIntent.slot(material: explicitMaterial, requested: certificateSlotID)
        }
        else if let identity = try PersonalIdentityVault.savedIdentities().first {
            selectedMaterial = identity.material
            selectedSlotID = identity.id
        }
        else { throw SideloadError.message(personalText("Import your certificate first.", "استورد شهادتك بالأول.")) }
        let device = (try? OwnCertificateDevice.require()) ?? ""
        let fm = FileManager.default
        let tempStarted = ProcessInfo.processInfo.systemUptime
        let cleanupBatch = MirsaManagedTmp.CleanupBatch()
        defer { cleanupBatch.finish() }
        let stage = try MirsaManagedTmp.begin("ota")
        cleanupBatch.append(stage)
        signingProgress?(PersonalSigningEvent(stage: .preparing, diagnosticLine: "[mirsa-time] temp-create-ota-including-registry-lock \(String(format: "%.6f", ProcessInfo.processInfo.systemUptime - tempStarted))s"))
        try fm.createDirectory(at: stage.appendingPathComponent("Payload"), withIntermediateDirectories: true)
        let input = try await Task.detached(priority: .utility) {
            let previous = RuntimeOriginalIPA.installDiagnosticSink { line in
                eventRelay.submit(PersonalSigningEvent(stage: .preparing, diagnosticLine: line))
            }
            defer { RuntimeOriginalIPA.restoreDiagnosticSink(previous) }
            RuntimeOriginalIPA.diagnosticEnvironment(source, stage: stage, label: "input")
            return try prepareSigningInput(source: source, sourceIsArchive: sourceIsArchive, stage: stage, control: control)
        }.value
        try control.checkpoint()
        try Task.checkCancellation()
        let material = selectedMaterial
        let recipeSourceID: String?
        if let autoUpdateSourceBundleID { recipeSourceID = autoUpdateSourceBundleID }
        else { recipeSourceID = await CertificateAutoUpdateIntent.sourceIdentity(input: input) }

        var options = explicitOptions ?? PersonalProjectOptions()
        if explicitOptions == nil { options.strictProfile = true }
        _ = options.strictProfile // Self-install requires a profile that actually covers this identity.
        let signingOptions = options
        let signed = try await PersonalEncryptionWarning.signWithConsent { consent in
            try PersonalCertificateSigner.sign(ipa: input, material: material, pairingPath: "", options: signingOptions, cachedUDID: device, control: control, allowEncryptedSigning: consent, cleanupBatch: cleanupBatch) { event in
                eventRelay.submit(event)
            }
        }
        eventRelay.flush()
        signingProgress?(PersonalSigningEvent(stage: .packaging, fraction: 1))
        let postSignStarted = ProcessInfo.processInfo.systemUptime
        func postSignTiming(_ name: String, _ start: TimeInterval) {
            signingProgress?(PersonalSigningEvent(stage: .packaging, diagnosticLine:
                "[mirsa-time] post-sign " + name + " " + String(format: "%.6f", ProcessInfo.processInfo.systemUptime - start) + "s"))
        }
        let kept: URL
        do { kept = try await Task.detached(priority: .utility) {
                let previous = RuntimeOriginalIPA.installDiagnosticSink { line in
                    let event = PersonalSigningEvent(stage: .packaging, diagnosticLine: line)
                    eventRelay.submit(event)
                }
                defer { RuntimeOriginalIPA.restoreDiagnosticSink(previous) }
                return try CertificateInstall.retain(signed.url, signedInfoPlist: signed.signedInfoPlist)
            }.value
            eventRelay.flush()
            postSignTiming("retain-move-and-proof-rehashes", postSignStarted)
        }
        catch { throw CertificateInstall.Failure.retained(CertificateInstall.retainedMessage(error, signed.url), signedURL: signed.url) }
        if let projectID,
           options.draftRevision == nil || UserDefaults.standard.string(forKey: "mirsa.project.revision." + projectID.uuidString) == options.draftRevision {
            let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MirsaSignedExports")
            let relative = kept.path.replacingOccurrences(of: base.path + "/", with: "")
            UserDefaults.standard.set(relative, forKey: "mirsa.project.signed." + projectID.uuidString)
        }
        let publicationStarted = ProcessInfo.processInfo.systemUptime
        retainedArchive?(kept)
        postSignTiming("publish-retained-path", publicationStarted)
        var autoUpdateIntent: CertificateAutoUpdateIntent?
        var autoUpdateHandedOff = false
        defer { if !autoUpdateHandedOff { autoUpdateIntent?.rollback() } }
        do {
        try control.checkpoint()
        try Task.checkCancellation()
        // Signing can change bundle ID, version and display name. The manifest
        // must describe the exact retained archive sent to either upload host.
        // The signer already validated/extracted the input and read this exact
        // post-signing plist. Re-extracting our deflated output can reject valid
        // highly-compressible resources (and needlessly duplicates large apps).
        let metadataStarted = ProcessInfo.processInfo.systemUptime
        let signedInfo = try signedMetadata(signed)
        guard let info = try PropertyListSerialization.propertyList(from: signedInfo, format: nil) as? [String: Any] else {
            throw SideloadError.message(personalText("Signed app metadata is invalid.", "معلومات التطبيق الموقّع غير صالحة."))
        }
        guard let bundleID = info["CFBundleIdentifier"] as? String,
              let version = info["CFBundleVersion"] as? String else { throw SideloadError.message(personalText("Missing application identity.", "هوية التطبيق ناقصة.")) }
        postSignTiming("signed-metadata", metadataStarted)
        let intentStarted = ProcessInfo.processInfo.systemUptime
        autoUpdateIntent = CertificateAutoUpdateIntent.stage(sourceBundleID: recipeSourceID, slotID: selectedSlotID,
            archive: kept, info: info, options: signingOptions, pending: autoUpdatePendingImport)
        postSignTiming("auto-update-intent", intentStarted)
        // The retained signed export is already durable and is the OTA source.
        // Historical-version hashing/copying is not installation validation.
        // Schedule it after handoff OR failure, without delaying either result.
        let archiveName = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? bundleID
        let archiveVersion = (info["CFBundleShortVersionString"] as? String) ?? version
        defer {
            Task { @MainActor in
                let started = ProcessInfo.processInfo.systemUptime
                await MirsaVersionArchive.shared.archiveForInstall(kept, bundleID: bundleID,
                    name: archiveName, version: archiveVersion, signed: true)
                postSignTiming("history-archive-after-handoff-or-failure", started)
            }
        }
        postSignTiming("ready-for-ota-route-total", postSignStarted)
        let size = ((try? fm.attributesOfItem(atPath: kept.path))?[.size] as? NSNumber)?.int64Value ?? 0
        let title = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? bundleID
        // Local route: HTTPS manifest from our broker, IPA bytes served from 127.0.0.1 on this device.
        // "Serving" is announced only with a running listener AND a reachable manifest. Handoff is only reported
        // after iOS actually requested the IPA from us; otherwise we stop and use upload with the real reason.
        // The installer prompt is shown AT MOST ONCE per signing attempt:
        // if the local handoff already opened it and iOS did not fetch in
        // time (user cancelled, was slow, or the app was backgrounded),
        // the upload fallback must NOT open it a second time. The signed
        // IPA is retained and installable later from the signed-apps
        // folder, which has its own Install button.
        var fallback: OTAUploadReason?
        var promptShown = false
        switch OTARouteSelector.select(fileReadable: fm.isReadableFile(atPath: kept.path) && size > 0) {
        case .upload(let reason): fallback = reason
        case .local:
            if let reason = try await tryLocalHandoff(file: kept, bundleID: bundleID, version: version, title: title, size: size,
                                                       control: control, promptShown: &promptShown,
                                                       onServing: { signingProgress?(PersonalSigningEvent(stage: .serving)) },
                                                       diagnostic: { line in signingProgress?(PersonalSigningEvent(stage: .serving, diagnosticLine: line)) }) {
                if promptShown {
                    // The prompt was already shown once; never open it
                    // again for this attempt. Surface the reason (the
                    // progress view shows it and the log records it) and
                    // report the failed attempt without claiming handoff.
                    // The signed IPA stays available for "Install later".
                    signingProgress?(PersonalSigningEvent(stage: .serving, fallbackReason: reason))
                    // URL acceptance without IPA bytes is not an install handoff.
                    // Preserve the signed export and leave auto-update intent uncommitted.
                    throw SideloadError.message(personalText(reason.english, reason.arabic))
                }
                fallback = reason
            } else {
                signingProgress?(PersonalSigningEvent(stage: .handedOff))
                autoUpdateHandedOff = true; autoUpdateIntent?.handedOff()
                return signed.verification
            }
        }
        OTARouteLog.last = fallback
        if let fallback { signingProgress?(PersonalSigningEvent(stage: .uploading, fallbackReason: fallback)) }
        let plan = try OTAChunkPlan(total: size)
        let auth = DiscoveryAuthClient(projectURL: URL(string: WebBackendConfig.defaultProject)!,
            publishableKey: WebBackendConfig.defaultPublishableKey, store: KeychainSessionStore(), http: SafeMetadataHTTP())
        func uploadDiagnostic(_ line: String) {
            signingProgress?(PersonalSigningEvent(stage: .uploading, diagnosticLine: line))
        }
        let token = try await OTAUploadWatchdog<String>.run(phase: "auth", diagnostic: uploadDiagnostic) { _ in
            try await auth.token(forceRefresh: false)
        }
        try control.checkpoint()
        try Task.checkCancellation()
        signingProgress?(PersonalSigningEvent(stage: .uploading))
        let uploadProgress: (Double) -> Void = { fraction in
            progress?(fraction)
            signingProgress?(PersonalSigningEvent(stage: .uploading, fraction: fraction))
        }
        let manifestURL: URL
        do {
            manifestURL = try await OTAUploadWatchdog<URL>.run(phase: "oracle", diagnostic: uploadDiagnostic) { touch in
                try await oracleUpload(file: kept, plan: plan, token: token, bundleID: bundleID, version: version, title: title) { fraction in
                    touch(); uploadProgress(fraction)
                }
            }
        } catch {
            try control.checkpoint()
            try Task.checkCancellation()
            guard !(error is CancellationError), (error as? URLError)?.code != .cancelled,
                  OTAFallbackPolicy.allows(error, size: size) else {
                let down = error is URLError || { if case OTAChunkError.server(let c)? = error as? OTAChunkError { return c >= 500 }; return false }()
                if down && size > OTAFallbackPolicy.limit {
                    throw SideloadError.message(personalText("Upload server unavailable. Large apps need it; try again later.", "سيرفر الرفع مو متاح. التطبيقات الكبيرة بتحتاجه، جرب بعدين."))
                }
                throw error
            }
            manifestURL = try await OTAUploadWatchdog<URL>.run(phase: "legacy", diagnostic: uploadDiagnostic) { touch in
                try await legacyUpload(file: kept, size: size, token: token, bundleID: bundleID, version: version, title: title) { fraction in
                    touch(); uploadProgress(fraction)
                }
            }
        }
        try control.checkpoint()
        try Task.checkCancellation()
        signingProgress?(PersonalSigningEvent(stage: .uploading, fraction: 1))
        signingProgress?(PersonalSigningEvent(stage: .connecting))
        let target = try OTAInstallLink.make(manifestURL: manifestURL)
        guard await UIApplication.shared.open(target) else {
            throw SideloadError.message(personalText("iOS could not open installation. Try again.", "iOS ما فتح التثبيت. جرب مرة تانية."))
        }
        signingProgress?(PersonalSigningEvent(stage: .handedOff))
        autoUpdateHandedOff = true; autoUpdateIntent?.handedOff()
        return signed.verification
        // Opening the installer is not evidence of successful device installation.
        // Keep the signed artifact even after handing off to iOS.
        } catch {
            throw CertificateInstall.Failure.retained(CertificateInstall.retainedMessage(error, kept), signedURL: kept)
        }
    }
}

extension CertificateOTA {
    /// Local serve + itms-services handoff for an already-signed archive.
    /// Returns nil when iOS actually requested the IPA; otherwise the reason
    /// the local route failed, so the caller can fall back to upload.
    /// Never re-signs: the archive is served byte-for-byte. Only a
    /// cancellation checkpoint throws.
    /// `promptShown` is a legacy name: true means iOS accepted the URL,
    /// not proof that a prompt was displayed or approved. A caller that sees a failure
    /// WITH the prompt shown must not open the installer again (no upload
    /// fallback): one prompt per attempt, after packaging.
    static func tryLocalHandoff(file: URL, bundleID: String, version: String, title: String, size: Int64,
                                control: PersonalSigningControl? = nil,
                                promptShown: inout Bool,
                                onServing: (() -> Void)? = nil,
                                diagnostic: ((String) -> Void)? = nil) async throws -> OTAUploadReason? {
        let handoffStarted = ProcessInfo.processInfo.systemUptime
        func trace(_ name: String, _ started: TimeInterval, result: String = "") {
            let line = "[mirsa-time] ota " + name + " " + String(format: "%.6f", ProcessInfo.processInfo.systemUptime - started) + "s" + result
            if let diagnostic { diagnostic(line) } else { RuntimeOriginalIPA.diagnosticLine(line) }
        }
        func begin(_ name: String) -> TimeInterval {
            let now = ProcessInfo.processInfo.systemUptime
            let line = "[mirsa-time] ota " + name + " begin"
            if let diagnostic { diagnostic(line) } else { RuntimeOriginalIPA.diagnosticLine(line) }
            return now
        }
        try Task.checkCancellation()
        defer { trace("local-handoff-total", handoffStarted) }
        let initStarted = begin("server-init")
        guard let server = try? LocalOTAServer(file: file) else { trace("server-init", initStarted, result: " failed"); return .fileUnavailable }
        trace("server-init", initStarted)
        defer {
            trace("local-transport-snapshot", handoffStarted, result: " " + server.diagnosticSnapshot)
            trace("manifest-observation", handoffStarted, result: " app-preflight-only installer-manifest-fetch=unknown")
        }
        var bg = UIBackgroundTaskIdentifier.invalid
        bg = UIApplication.shared.beginBackgroundTask(withName: "Mirsa local OTA") { server.stop(reason: .backgroundExpired) }
        let bgBox = OTABackgroundBox(bg)
        server.onStop = { bgBox.end() }
        var handedOff = false
        defer { if !handedOff { server.stop(); if OTARouteLog.active === server { OTARouteLog.active = nil } } }
        let listenStarted = begin("listener-start")
        guard let port = try? await server.start() else { trace("listener-start", listenStarted, result: " failed"); server.stop(); return .serverStartFailed }
        trace("listener-start", listenStarted)
        let manifestStarted = begin("manifest-build")
        guard let base = localManifestEndpoint,
              let manifest = LocalOTAManifest.url(base: base, port: port, token: server.token,
                  bundleID: bundleID, version: version, title: title, bytes: size),
              let target = try? OTAInstallLink.make(manifestURL: manifest) else { trace("manifest-build", manifestStarted, result: " failed"); server.stop(); return .manifestUnreachable }
        trace("manifest-build", manifestStarted)
        let preflightStarted = begin("https-manifest-preflight")
        let reachable = await LocalOTAManifest.preflight(manifest, port: port) { detail in
            trace("https-manifest-preflight-detail", preflightStarted, result: " " + detail)
        }
        trace("https-manifest-preflight", preflightStarted, result: reachable ? " reachable" : " unreachable")
        guard reachable else { server.stop(); return .manifestUnreachable }
        OTARouteLog.active?.stop(); OTARouteLog.active = server
        onServing?()
        try control?.checkpoint()
        // open() true only means iOS accepted the URL. It proves neither a
        // displayed/approved prompt, manifest retrieval, nor IPA download.
        try Task.checkCancellation()
        trace("lifecycle-before-open", handoffStarted, result: " state=\(UIApplication.shared.applicationState.rawValue) backgroundBudget=\(Int(min(86400, UIApplication.shared.backgroundTimeRemaining)))")
        let openStarted = begin("system-installer-open")
        let opened = await UIApplication.shared.open(target)
        if opened { promptShown = true }
        trace("system-installer-open", openStarted, result: opened ? " accepted" : " not-accepted")
        try Task.checkCancellation()
        guard opened else { server.stop(); return .noInstallerRequest }
        trace("lifecycle-after-open", handoffStarted, result: " state=\(UIApplication.shared.applicationState.rawValue) " + server.diagnosticSnapshot)
        let requestStarted = begin("first-ipa-request-wait-limit-15s")
        let got = await withTaskCancellationHandler { await server.awaitFirstRequest(timeout: 15) } onCancel: { server.stop(reason: .cancelled) }
        trace("first-ipa-request-wait", requestStarted, result: got ? " received" : " no-request")
        try control?.checkpoint()
        try Task.checkCancellation()
        guard got else { server.stop(); OTARouteLog.active = nil; return .noInstallerRequest }
        handedOff = true
        return nil
    }

    /// Install an already-signed archive from the signed-apps folder, without
    /// re-signing: the same serve + itms-services handoff the signing flow
    /// uses, with the same upload fallback when local serving is unavailable.
    /// Success means iOS requested the IPA, not that installation finished.
    static func installSignedArchive(url: URL) async throws {
        let fm = FileManager.default
        guard url.isFileURL, url.pathExtension.lowercased() == "ipa",
              fm.isReadableFile(atPath: url.path) else {
            throw SideloadError.message(personalText("This signed file is no longer available.", "ملف التوقيع ما عاد متاح."))
        }
        let identity: EncryptedLocalInstall.Identity
        do { identity = try EncryptedLocalInstall.identity(in: url) }
        catch { throw SideloadError.message(personalText("Signed app metadata is invalid.", "معلومات التطبيق الموقّع غير صالحة.")) }
        let size = ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            throw SideloadError.message(personalText("This signed file is no longer available.", "ملف التوقيع ما عاد متاح."))
        }
        // Same prompt-once rule as the signing flow: if the local handoff
        // already showed the installer prompt and iOS did not fetch in
        // time, do not open it a second time through the upload fallback.
        // No cause is inferred from a missing request; tapping Install again retries.
        switch OTARouteSelector.select(fileReadable: true) {
        case .local:
            var promptShown = false
            if let reason = try await tryLocalHandoff(file: url, bundleID: identity.bundleID, version: identity.version,
                                                       title: identity.title, size: size, promptShown: &promptShown) {
                if promptShown {
                    throw SideloadError.message(personalText("Installation did not start. Tap Install again to retry. ", "التثبيت ما بلّش. اضغط «تثبيت» مرة تانية للمحاولة. ") + personalText(reason.english, reason.arabic))
                }
            } else { return }
        case .upload: break
        }
        // Upload fallback, same as the signing flow.
        let plan = try OTAChunkPlan(total: size)
        let auth = DiscoveryAuthClient(projectURL: URL(string: WebBackendConfig.defaultProject)!,
            publishableKey: WebBackendConfig.defaultPublishableKey, store: KeychainSessionStore(), http: SafeMetadataHTTP())
        func uploadDiagnostic(_ line: String) { RuntimeOriginalIPA.diagnosticLine(line) }
        let token = try await OTAUploadWatchdog<String>.run(phase: "auth", diagnostic: uploadDiagnostic) { _ in
            try await auth.token(forceRefresh: false)
        }
        let manifestURL: URL
        do {
            manifestURL = try await OTAUploadWatchdog<URL>.run(phase: "oracle", diagnostic: uploadDiagnostic) { touch in
                try await oracleUpload(file: url, plan: plan, token: token, bundleID: identity.bundleID,
                                       version: identity.version, title: identity.title) { _ in touch() }
            }
        } catch {
            guard OTAFallbackPolicy.allows(error, size: size) else { throw error }
            manifestURL = try await OTAUploadWatchdog<URL>.run(phase: "legacy", diagnostic: uploadDiagnostic) { touch in
                try await legacyUpload(file: url, size: size, token: token, bundleID: identity.bundleID,
                                       version: identity.version, title: identity.title) { _ in touch() }
            }
        }
        let target = try OTAInstallLink.make(manifestURL: manifestURL)
        guard await UIApplication.shared.open(target) else {
            throw SideloadError.message(personalText("iOS could not open installation. Try again.", "iOS ما فتح التثبيت. جرب مرة تانية."))
        }
    }

    static let brokerURL = URL(string: WebBackendConfig.defaultProject + "/functions/v1/certificate-ota?action=oracle-session")!
    static func oracleUpload(file: URL, plan: OTAChunkPlan, token: String, bundleID: String, version: String, title: String, progress: ((Double) -> Void)?) async throws -> URL {
        var req = URLRequest(url: brokerURL, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["bundleID": bundleID, "version": version, "title": title, "bytes": Int(plan.total)])
        let cfg = URLSessionConfiguration.ephemeral; cfg.httpCookieStorage = nil
        let s = URLSession(configuration: cfg, delegate: OTANoRedirect(), delegateQueue: nil)
        defer { s.invalidateAndCancel() }
        let (d, resp) = try await s.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw OTAChunkError.server(code) }
        let session = try OTAOracleWire.session(from: d)
        return try await OTAChunkUploader.run(file: file, total: plan.total, session: session) { f in
            DispatchQueue.main.async { progress?(f) }
        }
    }
    static func legacyUpload(file: URL, size: Int64, token: String, bundleID: String, version: String, title: String, progress: ((Double) -> Void)? = nil) async throws -> URL {
        let metadata: [String: Any] = ["bundleID": bundleID, "version": version, "title": title, "bytes": Int(size)]
        let data = try JSONSerialization.data(withJSONObject: metadata)
        var request = URLRequest(url: endpoint, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(String(size), forHTTPHeaderField: "Content-Length")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        request.setValue(String(decoding: data, as: UTF8.self).addingPercentEncoding(withAllowedCharacters: allowed), forHTTPHeaderField: "x-mirsa-metadata")
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        let delegate = OTAProgressDelegate()
        delegate.set { sent in
            DispatchQueue.main.async { progress?(min(Double(sent) / Double(max(1, size)), 1)) }
        }
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (response, http) = try await session.upload(for: request, fromFile: file)
        guard (http as? HTTPURLResponse)?.statusCode == 200,
              let result = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              let manifest = result["manifestURL"] as? String,
              let url = URL(string: manifest), url.scheme == "https", url.host == endpoint.host,
              url.path == endpoint.path, url.user == nil, url.password == nil else {
            throw SideloadError.message(personalText("Temporary OTA upload failed or quota reached.", "رفع التثبيت المؤقت فشل أو وصل للحد المسموح."))
        }
        return url
    }
}

enum OwnCertificateDevice {
    static let message = "قراءة الجهاز اختيارية للتحقق من شمول البروفايل. بدونها فيك توقّع وتفتح مثبّت iOS، بس شمول هالجهاز مو متحقق منه."
    static var query: [String: Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"mirsa.owncert.realdevice.v1", kSecAttrAccount as String:"device", kSecAttrSynchronizable as String:false]
    }
    static func clear() { SecItemDelete(query as CFDictionary); try? FileManager.default.removeItem(at:bindingFile) }
    static var bindingFile: URL {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("owncert-install-binding")
    }
    static func validRecord(_ value: [String:String], vendor: String?, installation: String?) -> Bool {
        guard let vendor, !vendor.isEmpty, let installation, !installation.isEmpty else { return false }
        guard value["binding"] == vendor, value["installation"] == installation, let id=value["udid"] else { return false }
        return id.range(of:"^(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})$",options:.regularExpression) != nil
    }
    static func require() throws -> String {
        var q=query; q[kSecReturnData as String]=true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&item)==errSecSuccess, let data=item as? Data,
              let value=try? JSONDecoder().decode([String:String].self,from:data),
              validRecord(value, vendor:UIDevice.current.identifierForVendor?.uuidString, installation:try? String(contentsOf:bindingFile,encoding:.utf8)),
              let id=value["udid"], !id.isEmpty else {
            clear(); throw SideloadError.message(message)
        }
        return id
    }
    @MainActor static func setup() async throws {
        clear()
        let path=PairingController.pairingFilePath()
        let output=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:output) }
        try await Task.detached {
            try IPAEditorService.run("read_device_once",input:URL(fileURLWithPath:path),output:output)
        }.value
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:output.path)
        let udid=try String(contentsOf:output,encoding:.utf8)
        try store(udid: udid)
    }

    /// Stores a UDID from any source (pairing read, mobileconfig POST,
    /// manual entry) in the same device-bound Keychain record `require()`
    /// reads. Replaces any previous record; a failed store leaves the old
    /// one alone (setup's old clear-first behaviour is gone on purpose).
    static func store(udid: String) throws {
        guard let binding=UIDevice.current.identifierForVendor?.uuidString else { throw SideloadError.message(message) }
        let clean=udid.trimmingCharacters(in:.whitespacesAndNewlines)
        let installation=UUID().uuidString
        try FileManager.default.createDirectory(at:bindingFile.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(installation.utf8).write(to:bindingFile,options:[.atomic,.completeFileProtection])
        var file=bindingFile
        var resource=URLResourceValues(); resource.isExcludedFromBackup=true
        try file.setResourceValues(resource)
        guard validRecord(["udid":clean,"binding":binding,"installation":installation],vendor:binding,installation:installation) else { clear(); throw SideloadError.message(message) }
        clear()
        let data=try JSONEncoder().encode(["udid":clean,"binding":binding,"installation":installation])
        var q=query; q[kSecValueData as String]=data
        q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(q as CFDictionary,nil)==errSecSuccess else { throw SideloadError.message(message) }
    }

    /// Validates a hand-typed UDID (40 hex chars, or 8 hex, a hyphen, then
    /// 16 hex) and stores it like a pairing read.
    static func storeManual(_ raw: String) throws -> String {
        let clean=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard clean.range(of:"^(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})$",options:.regularExpression) != nil else {
            throw SideloadError.message(personalText("That UDID doesn't look right. It is 40 hex characters, or 8 hex, a hyphen, then 16 hex.", "هالـ UDID مو صحيح. هو 40 حرف ست عشري، أو 8 أحرف ثم شرطة ثم 16 حرف."))
        }
        try store(udid: clean)
        return clean
    }

    /// Reads the UDID once through a temporary "Profile Service" .mobileconfig:
    /// the profile asks iOS for the UDID only and POSTs it back to a local
    /// listener on 127.0.0.1. The profile does nothing else; the user can
    /// delete it from Settings afterwards. The listener lives at most 3
    /// minutes — install the profile quickly after it opens.
    @MainActor static func captureViaProfile() async throws -> String {
        let udid = try await UDIDProfileCapture().run()
        try store(udid: udid)
        return udid
    }
}

/// One-shot local server for the UDID-capture profile (patch #47). Serves the
/// .mobileconfig on 127.0.0.1 and waits for iOS to POST the device attributes
/// back to /udid. Stops after the first UDID or after 3 minutes.
private final class UDIDProfileCapture: @unchecked Sendable {
    private var listener: NWListener?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var profile: Data?
    private var port: UInt16?
    private var continuation: CheckedContinuation<String, Error>?
    private var done = false
    private let lock = NSLock()
    /// Live connections, kept alive until they finish (a connection only
    /// retains itself through its receive cycle while data is flowing).
    private var connections: [ObjectIdentifier: UDIDProfileConnection] = [:]

    func run() async throws -> String {
        bgTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            self?.finish(with: .failure(SideloadError.message(personalText("Time ran out. Install the profile from Settings within 3 minutes and try again.", "انتهت المهلة — ثبّت البروفايل من الإعدادات خلال 3 دقايق وجرّب مرة تانية."))))
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let l = try? NWListener(using: params) else {
            stop()
            throw SideloadError.message(personalText("Couldn't start the local server.", "ما قدرت شغّل السيرفر المحلي."))
        }
        listener = l
        l.newConnectionHandler = { [weak self] conn in
            guard let self, let profile = self.profile, let port = self.port else { conn.cancel(); return }
            let c = UDIDProfileConnection(conn: conn, capture: self, profile: profile, port: port)
            self.track(c)
            c.start()
        }
        l.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                guard let port = l.port?.rawValue else { return }
                self.port = port
                self.profile = Self.profileXML(port: port)
                Task { @MainActor in
                    if let u = URL(string: "http://127.0.0.1:\(port)/udid.mobileconfig") { UIApplication.shared.open(u) }
                }
            case .failed(let error):
                self.finish(with: .failure(error))
            default: break
            }
        }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            lock.lock(); continuation = c; lock.unlock()
            l.start(queue: .global())
            Task { try? await Task.sleep(nanoseconds: 180_000_000_000); self.finish(with: .failure(SideloadError.message(personalText("Time ran out. Install the profile from Settings within 3 minutes and try again.", "انتهت المهلة — ثبّت البروفايل من الإعدادات خلال 3 دقايق وجرّب مرة تانية.")))) }
        }
    }

    fileprivate func track(_ c: UDIDProfileConnection) {
        lock.lock(); connections[ObjectIdentifier(c)] = c; lock.unlock()
    }

    fileprivate func untrack(_ c: UDIDProfileConnection) {
        lock.lock(); connections.removeValue(forKey: ObjectIdentifier(c)); lock.unlock()
    }

    fileprivate func finish(with result: Result<String, Error>) {
        lock.lock()
        guard !done, let c = continuation else { lock.unlock(); return }
        done = true; continuation = nil
        lock.unlock()
        switch result {
        case .success:
            // Keep the listener briefly so the /done redirect after the UDID
            // POST still lands, then shut everything down.
            Task { try? await Task.sleep(nanoseconds: 30_000_000_000); self.stop() }
        case .failure:
            stop()
        }
        c.resume(with: result)
    }

    private func stop() {
        listener?.cancel(); listener = nil
        lock.lock(); connections.removeAll(); lock.unlock()
        if bgTask != .invalid {
            let t = bgTask; bgTask = .invalid
            Task { @MainActor in UIApplication.shared.endBackgroundTask(t) }
        }
    }

    /// "Profile Service" payload: iOS POSTs the requested device attributes
    /// to the URL when the user installs the profile. Only the UDID is asked
    /// for. Served as application/x-apple-aspen-config.
    private static func profileXML(port: UInt16) -> Data {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        <key>PayloadContent</key>
        <array>
        <dict>
        <key>PayloadContent</key>
        <dict>
        <key>URL</key>
        <string>http://127.0.0.1:\(port)/udid</string>
        <key>DeviceAttributes</key>
        <array><string>UDID</string></array>
        </dict>
        <key>PayloadDescription</key>
        <string>قراءة UDID هالجهاز بس، مشان مرسى يتحقق إنو البروفايل بيشملو.</string>
        <key>PayloadDisplayName</key>
        <string>Mirsa — قراءة UDID</string>
        <key>PayloadIdentifier</key>
        <string>com.alaa.mirsa.udid-service</string>
        <key>PayloadType</key>
        <string>Profile Service</string>
        <key>PayloadUUID</key>
        <string>\(UUID().uuidString)</string>
        <key>PayloadVersion</key>
        <integer>1</integer>
        </dict>
        </array>
        <key>PayloadDescription</key>
        <string>بروفايل لمرة وحدة لقراءة UDID هالجهاز بس. فيك تحذفو من الإعدادات بعد ما ينحفظ.</string>
        <key>PayloadDisplayName</key>
        <string>Mirsa — قراءة UDID</string>
        <key>PayloadIdentifier</key>
        <string>com.alaa.mirsa.udid</string>
        <key>PayloadOrganization</key>
        <string>Mirsa</string>
        <key>PayloadType</key>
        <string>Configuration</string>
        <key>PayloadUUID</key>
        <string>\(UUID().uuidString)</string>
        <key>PayloadVersion</key>
        <integer>1</integer>
        </dict>
        </plist>
        """
        return Data(xml.utf8)
    }
}

/// One connection of the UDID-capture server: reads the request (headers, then
/// the body up to Content-Length), answers the profile / the UDID POST / the
/// done page, then closes.
private final class UDIDProfileConnection {
    let conn: NWConnection
    weak var capture: UDIDProfileCapture?
    let profile: Data
    let port: UInt16
    var buffer = Data()

    init(conn: NWConnection, capture: UDIDProfileCapture, profile: Data, port: UInt16) {
        self.conn = conn; self.capture = capture; self.profile = profile; self.port = port
    }

    func start() {
        conn.start(queue: .global())
        receive()
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty { buffer.append(data) }
            if error != nil { conn.cancel(); capture?.untrack(self); return }
            if let response = self.response() {
                conn.send(content: response, completion: .contentProcessed { _ in self.conn.cancel(); self.capture?.untrack(self) })
                return
            }
            if isComplete { conn.cancel(); capture?.untrack(self); return }
            receive()
        }
    }

    /// Returns the full response once the request is complete, nil while more
    /// bytes are still needed.
    private func response() -> Data? {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]), path = String(parts[1])
        var contentLength = 0
        for line in lines.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1)
            if kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                contentLength = Int(kv[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        let bodyStart = headerEnd.upperBound
        guard buffer.count >= bodyStart + contentLength else { return nil }
        let body = buffer[bodyStart..<(bodyStart + contentLength)]
        switch (method, path) {
        case ("GET", "/udid.mobileconfig"):
            return http(status: 200, contentType: "application/x-apple-aspen-config", body: profile)
        case ("POST", "/udid"):
            if let udid = Self.extractUDID(from: Data(body)) {
                capture?.finish(with: .success(udid))
                return http(status: 301, contentType: "text/html", body: Data(), location: "http://127.0.0.1:\(port)/done")
            }
            return http(status: 400, contentType: "text/plain", body: Data("no UDID".utf8))
        case ("GET", "/done"):
            let html = """
            <!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Mirsa</title></head><body style="font-family:-apple-system; text-align:center; padding:40px 20px;"><h2>✓ تم حفظ UDID جهازك</h2><p>فيك تحذف بروفايل «Mirsa — قراءة UDID» من الإعدادات ← عام ← VPN وإدارة الأجهزة.</p></body></html>
            """
            return http(status: 200, contentType: "text/html; charset=utf-8", body: Data(html.utf8))
        default:
            return http(status: 404, contentType: "text/plain", body: Data("not found".utf8))
        }
    }

    private func http(status: Int, contentType: String, body: Data, location: String? = nil) -> Data {
        var head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : status == 301 ? "Moved Permanently" : status == 400 ? "Bad Request" : "Not Found")\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if let location { head += "Location: \(location)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8); out.append(body)
        return out
    }

    /// The POST body is a PKCS#7 signed blob; the plist XML sits inside as
    /// plain text, so the UDID is pulled out by pattern, then validated
    /// against the same shape `require()` accepts.
    private static func extractUDID(from body: Data) -> String? {
        let text = String(decoding: body, as: UTF8.self)
        let pattern = "<key>UDID</key>\\s*<string>\\s*([0-9A-Fa-f]{40}|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16})\\s*</string>"
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
}

/// Ends a UIKit background task exactly once from any thread.
final class OTABackgroundBox: @unchecked Sendable {
    private let lock = NSLock(); private var id: UIBackgroundTaskIdentifier
    init(_ id: UIBackgroundTaskIdentifier) { self.id = id }
    func end() {
        lock.lock(); let i = id; id = .invalid; lock.unlock()
        guard i != .invalid else { return }
        DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(i) }
    }
}
