import SwiftUI
import UIKit

/// Read-only pre-install summary card: signing diagnostics plus the IPA's
/// streamed SHA-256 with an optional paste-to-verify field. It only displays
/// and copies; signing and installation stay untouched.
struct PreInstallCheckCard: View {
    let url: URL
    let appBundleID: String
    let isSigned: Bool?
    let identity: PersonalIdentityVault.SavedIdentity?

    @State private var cachedReport: PreInstallDiagnostics.Report?
    @State private var cachedReportKey: DiagnosticsKey?
    @State private var digest: IPASHA256.Digest?
    @State private var hashedURL: URL?
    @State private var hashError: String?
    @State private var expectedHash = ""
    @State private var copied = false

    /// Inputs the cached report depends on: URL, saved identity (which owns the
    /// profile bytes) and the IPA metadata. Typing in the expected-hash field
    /// changes none of these, so the profile plist is parsed once per input
    /// rather than on every keystroke.
    private struct DiagnosticsKey: Equatable {
        let url: URL
        let identityID: String?
        let profileByteCount: Int
        let appBundleID: String
        let isSigned: Bool?
    }

    var body: some View {
        let report = currentReport
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(tr("Pre-install check", "فحص ما قبل التثبيت"), systemImage: "checkmark.shield")
                    .font(.subheadline.weight(.bold)).foregroundStyle(MirsaPalette.accentSoft)
                Spacer(minLength: 0)
                summaryChip(report)
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(report.findings, id: \.code) { finding in
                    row(finding, report: report)
                }
            }
            Divider().opacity(0.25)
            shaSection
            Text(tr("Local checks only. This does not verify certificate trust or revocation.",
                    "فحوصات محلية بس. ما بتتحقق من ثقة الشهادة أو إلغائها."))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .appsGlass(cornerRadius: 23)
        .accessibilityIdentifier("mirsa.preinstall.card")
        .task(id: diagnosticsKey) { cacheReport() }
        .task(id: url) { await computeDigest() }
    }

    // MARK: Diagnostics

    private var diagnosticsKey: DiagnosticsKey {
        DiagnosticsKey(url: url,
                       identityID: identity?.id,
                       profileByteCount: identity?.material.profile.count ?? 0,
                       appBundleID: appBundleID,
                       isSigned: isSigned)
    }

    private var input: PreInstallDiagnostics.Input {
        let profile = identity.flatMap { PreInstallDiagnostics.profileSummary(from: $0.material.profile) }
        let profileBundleID = PreInstallDiagnostics.bundleID(fromApplicationIdentifier: profile?.applicationIdentifier ?? identity?.bundleID)
        return PreInstallDiagnostics.Input(
            now: Date(),
            identityExpiry: identity?.expiry,
            profileExpiry: profile?.expiration,
            // SavedIdentity.teamID is read from the provisioning profile itself
            // (al_personal_p12_import returns profile.team_id()), so passing it
            // as a certificate team would compare the profile with itself.
            certificateTeamID: nil,
            profileTeamID: profile?.teamID ?? identity?.teamID,
            profileBundleID: profileBundleID,
            appBundleID: appBundleID,
            isSigned: isSigned)
    }

    private var currentReport: PreInstallDiagnostics.Report {
        if let cachedReport, cachedReportKey == diagnosticsKey { return cachedReport }
        return PreInstallDiagnostics.analyze(input)
    }

    @MainActor private func cacheReport() {
        cachedReport = PreInstallDiagnostics.analyze(input)
        cachedReportKey = diagnosticsKey
    }

    private func summaryTitle(_ report: PreInstallDiagnostics.Report) -> String {
        if report.hasErrors { return tr("Needs attention", "بدها انتباه") }
        if report.hasWarnings { return tr("Warnings", "تحذيرات") }
        return tr("No issues found", "ما في مشاكل")
    }

    private func summaryColor(_ report: PreInstallDiagnostics.Report) -> Color {
        if report.hasErrors { return MirsaPalette.danger }
        if report.hasWarnings { return MirsaPalette.warning }
        return MirsaPalette.success
    }

    private func summaryChip(_ report: PreInstallDiagnostics.Report) -> some View {
        let color = summaryColor(report)
        return Text(summaryTitle(report))
            .font(.caption2.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
            .accessibilityIdentifier("mirsa.preinstall.summary")
    }

    private func badgeIcon(_ severity: PreInstallDiagnostics.Severity) -> String {
        switch severity {
        case .error: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .ok: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private func badgeColor(_ severity: PreInstallDiagnostics.Severity) -> Color {
        switch severity {
        case .error: return MirsaPalette.danger
        case .warning: return MirsaPalette.warning
        case .ok: return MirsaPalette.success
        case .info: return MirsaPalette.textTertiary
        }
    }

    private func dayValue(_ finding: PreInstallDiagnostics.Finding, fallback: Int?) -> Int {
        finding.primary.flatMap { Int($0) } ?? fallback ?? 0
    }

    private func row(_ finding: PreInstallDiagnostics.Finding, report: PreInstallDiagnostics.Report) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: badgeIcon(finding.severity))
                .font(.footnote).foregroundStyle(badgeColor(finding.severity)).padding(.top, 1)
            Text(message(for: finding, report: report))
                .font(.footnote).foregroundStyle(MirsaPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func message(for finding: PreInstallDiagnostics.Finding, report: PreInstallDiagnostics.Report) -> String {
        switch finding.code {
        case .identityExpiryUnknown:
            return tr("Signing identity expiry is unavailable.", "تاريخ انتهاء هوية التوقيع غير متاح.")
        case .identityExpired:
            return tr("Signing identity expired (certificate or profile).", "هوية التوقيع منتهية (الشهادة أو البروفايل).")
        case .identityExpiringSoon:
            return String(format: tr("Signing identity expires in %d days (earliest of certificate and profile).",
                                     "هوية التوقيع بتنتهي بعد %d يوم (الأقرب بين الشهادة والبروفايل)."),
                          dayValue(finding, fallback: report.identityDaysLeft))
        case .identityValid:
            return String(format: tr("Signing identity: %d days left (earliest of certificate and profile).",
                                     "هوية التوقيع: باقي %d يوم (الأقرب بين الشهادة والبروفايل)."),
                          dayValue(finding, fallback: report.identityDaysLeft))
        case .profileExpiryUnknown:
            return tr("Provisioning profile expiry is unavailable.", "تاريخ انتهاء البروفايل غير متاح.")
        case .profileExpired:
            return tr("Provisioning profile expired.", "البروفايل منتهي.")
        case .profileExpiringSoon:
            return String(format: tr("Provisioning profile expires in %d days.", "البروفايل بينتهي بعد %d يوم."),
                          dayValue(finding, fallback: report.profileDaysLeft))
        case .profileValid:
            return String(format: tr("Provisioning profile: %d days left.", "البروفايل: باقي %d يوم."),
                          dayValue(finding, fallback: report.profileDaysLeft))
        case .teamIDProfileOnly:
            return String(format: tr("Profile Team ID: %@ (certificate team is not verified separately).",
                                     "معرّف فريق البروفايل: %@ (فريق الشهادة ما منتحقق منه بشكل منفصل)."),
                          finding.primary ?? "")
        case .teamIDUnknown:
            return tr("Team ID check is unavailable.", "فحص معرّف الفريق غير متاح.")
        case .teamIDMatch:
            return String(format: tr("Team ID matches the profile: %@", "معرّف الفريق مطابق للبروفايل: %@"),
                          finding.primary ?? "")
        case .teamIDMismatch:
            return String(format: tr("Certificate team %@ does not match profile team %@.", "فريق الشهادة %@ ما بيطابق فريق البروفايل %@."),
                          finding.primary ?? "", finding.secondary ?? "")
        case .bundleIDUnknown:
            return tr("Bundle ID check is unavailable.", "فحص معرّف التطبيق غير متاح.")
        case .bundleIDMatch:
            return String(format: tr("Bundle ID matches the profile: %@", "معرّف التطبيق مطابق للبروفايل: %@"),
                          finding.primary ?? "")
        case .bundleIDWildcardMatch:
            return String(format: tr("Bundle ID fits the profile wildcard: %@", "معرّف التطبيق بيطابق بروفايل بحرف مفتوح: %@"),
                          finding.secondary ?? "")
        case .bundleIDMismatch:
            return String(format: tr("App bundle ID %@ is not covered by the profile %@.", "معرّف التطبيق %@ مو مشمول بالبروفايل %@."),
                          finding.primary ?? "", finding.secondary ?? "")
        case .signatureUnknown:
            return tr("Signature presence is unknown.", "ما منعرف إذا في توقيع.")
        case .unsignedApp:
            return tr("App is unsigned; the selected certificate will sign it.", "التطبيق مو موقّع؛ الشهادة المختارة رح توقّعه.")
        case .signedApp:
            return tr("App already has a signature; signing will replace it.", "التطبيق فيه توقيع أصلاً؛ التوقيع الجديد بيستبدله.")
        }
    }

    // MARK: SHA-256

    private var verification: IPASHA256.ExpectedHashResult {
        guard let digest, hashedURL == url else { return .computedOnly }
        return IPASHA256.verify(computed: digest.hex, expected: expectedHash)
    }

    @ViewBuilder private var shaSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(tr("IPA SHA-256", "بصمة الملف SHA-256"), systemImage: "number")
                .font(.caption.weight(.bold)).foregroundStyle(MirsaPalette.textSecondary)
            if let digest, hashedURL == url {
                HStack(alignment: .top, spacing: 10) {
                    Text(digest.hex)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(MirsaPalette.textPrimary.opacity(0.85))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { copy(digest.hex) } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption).foregroundStyle(MirsaPalette.accentSoft)
                    }
                    .buttonStyle(.mirsaPress)
                    .accessibilityLabel(tr("Copy SHA-256", "نسخ البصمة"))
                    .accessibilityIdentifier("mirsa.preinstall.sha256.copy")
                }
                Text(String(format: tr("File size: %@", "حجم الملف: %@"),
                            ByteCountFormatter.string(fromByteCount: digest.fileSize, countStyle: .file)))
                    .font(.caption2).foregroundStyle(.secondary)
                TextField(tr("Paste expected SHA-256 (optional)", "الصق البصمة المتوقعة (اختياري)"), text: $expectedHash)
                    .font(.system(.caption, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(10)
                    .background(MirsaPalette.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityIdentifier("mirsa.preinstall.sha256.expected")
                verificationLine
            } else if let hashError, hashedURL == url {
                Text(hashError).font(.caption2).foregroundStyle(.orange)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(tr("Computing…", "عم نحسب…")).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("mirsa.preinstall.sha256")
    }

    @ViewBuilder private var verificationLine: some View {
        switch verification {
        case .verified:
            Text(tr("Verified — hashes match.", "مطابق — البصمتين نفس الشي."))
                .font(.caption2.weight(.semibold)).foregroundStyle(MirsaPalette.success)
        case .mismatch:
            Text(tr("Mismatch — the hash does not match.", "غير مطابق — البصمة مختلفة."))
                .font(.caption2.weight(.semibold)).foregroundStyle(MirsaPalette.danger)
        case .invalidExpectedHash:
            Text(tr("Expected hash must be 64 hexadecimal characters.", "البصمة المتوقعة لازم تكون 64 حرف hex."))
                .font(.caption2.weight(.semibold)).foregroundStyle(MirsaPalette.warning)
        case .computedOnly:
            EmptyView()
        }
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        copied = true
    }

    @MainActor private func computeDigest() async {
        let source = url
        // Keyed by `.task(id: url)`: reset every per-file piece of state before
        // hashing a new URL so a previous file's digest, expected hash, error or
        // "Computing…" progress can never leak into the new file's row.
        digest = nil
        hashedURL = source
        hashError = nil
        expectedHash = ""
        copied = false
        do {
            let result = try await Self.streamDigest(of: source)
            guard hashedURL == source, !Task.isCancelled else { return }
            digest = result
        } catch is CancellationError {
            // The URL changed or the sheet was dismissed mid-read.
        } catch {
            guard hashedURL == source, !Task.isCancelled else { return }
            hashError = error.localizedDescription
        }
    }

    /// Runs the blocking chunked read off the main actor while forwarding the
    /// SwiftUI `.task` cancellation to the cooperative `isCancelled` loop, so
    /// dismissing the sheet stops hashing a large IPA immediately.
    private nonisolated static func streamDigest(of source: URL) async throws -> IPASHA256.Digest {
        let worker = Task.detached(priority: .utility) {
            try IPASHA256.hash(fileAt: source, isCancelled: { Task.isCancelled })
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
