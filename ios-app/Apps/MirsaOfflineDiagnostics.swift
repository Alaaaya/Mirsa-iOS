import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// User-facing, strictly offline, sanitized diagnostics report generator.
/// Separate from owner-only `MirsaOwnerDiagnostics`. Makes zero network calls and
/// never includes credentials, emails, DSID, device IDs, bundle IDs, app names, or file paths.
enum MirsaOfflineDiagnostics {
    struct Snapshot: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let generatedAtUTC: String
        let appVersion: String
        let appBuild: String
        let osDescription: String
        let deviceClass: String
        let language: String
        let theme: String
        let reduceMotion: Bool
        let reduceTransparency: Bool
        let signingCompression: String
        let installAfterSigning: Bool
        let deleteAfterInstall: Bool
        let savedPresetCount: Int
        let recentSanitizedEvents: [String]
    }

    private static let isoFormatter = ISO8601DateFormatter()

    static func build(
        reduceMotion: Bool = false,
        reduceTransparency: Bool = false,
        savedPresetCount: Int = 0,
        rawRecentEvents: [String] = []
    ) -> Snapshot {
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "unknown"
        let build = (info?["CFBundleVersion"] as? String) ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        #if canImport(UIKit)
        let deviceClass = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        let deviceClass = "unknown"
        #endif
        let boundedRaw = Array(rawRecentEvents.suffix(50))
        let sanitized = MirsaDiagnosticPrivacy.lines(boundedRaw)
            .map { String($0.prefix(512)) }
        return Snapshot(
            schemaVersion: 1,
            generatedAtUTC: isoFormatter.string(from: Date()),
            appVersion: version,
            appBuild: build,
            osDescription: os,
            deviceClass: deviceClass,
            language: AppLanguageStore.snapshot.rawValue,
            theme: MirsaTheme.current.rawValue,
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            signingCompression: MirsaSigningSettings.compressionLevel.rawValue,
            installAfterSigning: MirsaSigningSettings.installAfterSigning,
            deleteAfterInstall: MirsaSigningSettings.deleteAfterInstall,
            savedPresetCount: max(0, savedPresetCount),
            recentSanitizedEvents: sanitized
        )
    }

    static func renderJSON(_ snapshot: Snapshot) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

/// Standalone SwiftUI card to generate, preview, copy, or share an offline sanitized report.
struct MirsaOfflineDiagnosticsCard: View {
    var recentEvents: [String] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObservedObject private var presets = MirsaPresetsStore.shared
    @State private var reportText = ""
    @State private var generating = false
    @State private var copied = false

    private var dir: LayoutDirection {
        (AppLanguageStore.snapshot == .arabic || AppLanguageStore.snapshot == .sorani) ? .rightToLeft : .leftToRight
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            HStack(spacing: MirsaSpacing.s) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.mint)
                Text(tr5("Offline Diagnostics", "تقرير تشخيصي بدون إنترنت",
                         de: "Offline-Diagnose", ckb: "پشکنینی بێ ئینتەرنێت", kmr: "Teşxîsa Bê Înternet"))
                    .font(MirsaFont.sectionTitle)
                    .foregroundStyle(MirsaPalette.textPrimary)
                Spacer()
                Button { generate() } label: {
                    if generating {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.8)
                            Text(tr5("Generating…", "جارٍ التوليد…", de: "Wird erstellt…", ckb: "دروست دەکرێت…", kmr: "Tê çêkirin…"))
                        }
                    } else {
                        Text(tr5("Generate", "توليد", de: "Erstellen", ckb: "دروستکردن", kmr: "Çêbike"))
                    }
                }
                .disabled(generating)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("mirsa-offline-diag-generate")
            }

            Text(tr5("Creates a local summary stripped of tokens, emails, device IDs, app names, and file paths.",
                     "يُنشئ ملخّصاً محلياً خالياً من التوكنات والإيميلات ومعرّفات الجهاز وأسماء التطبيقات والمسارات.",
                     de: "Erstellt eine lokale Zusammenfassung ohne Token, E-Mails, Geräte-IDs oder Pfade.",
                     ckb: "پوختەیەکی ناوخۆیی بێ تۆکن و ئیمەیڵ و ناسنامەی ئامێر و ڕێچکە دروست دەکات.",
                     kmr: "Kurteyeke herêmî bêyî token, e-name, nasnameya cîhazê û riyan çêdike."))
                .font(.caption)
                .foregroundStyle(MirsaPalette.textSecondary)

            if !reportText.isEmpty {
                ScrollView(.vertical) {
                    Text(reportText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MirsaPalette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(maxHeight: 160)
                .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .environment(\.layoutDirection, .leftToRight)

                HStack(spacing: MirsaSpacing.s) {
                    #if canImport(UIKit)
                    Button {
                        UIPasteboard.general.string = reportText
                        copied = true
                    } label: {
                        Label(copied
                              ? tr5("Copied", "تم النسخ", de: "Kopiert", ckb: "لەبەرگیرایەوە", kmr: "Hat kopîkirin")
                              : tr5("Copy", "نسخ", de: "Kopieren", ckb: "لەبەرگرتنەوە", kmr: "Kopî bike"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    #endif

                    ShareLink(item: reportText) {
                        Label(tr5("Share", "مشاركة", de: "Teilen", ckb: "هاوبەشکردن", kmr: "Parve bike"),
                              systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(MirsaSpacing.m)
        .mirsaCard()
        .environment(\.layoutDirection, dir)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mirsa-offline-diag-card")
    }

    private func generate() {
        guard !generating else { return }
        copied = false
        generating = true
        let rm = reduceMotion
        let rt = reduceTransparency
        let presetCount = presets.customPresets.count
        let events = recentEvents
        Task {
            let rendered = await Task.detached(priority: .userInitiated) {
                let snap = MirsaOfflineDiagnostics.build(
                    reduceMotion: rm,
                    reduceTransparency: rt,
                    savedPresetCount: presetCount,
                    rawRecentEvents: events
                )
                return MirsaOfflineDiagnostics.renderJSON(snap)
            }.value
            reportText = rendered
            generating = false
        }
    }
}
