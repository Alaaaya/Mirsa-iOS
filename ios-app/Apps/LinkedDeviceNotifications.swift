import SwiftUI
import UIKit

/// Notifications via the official app (patch #10): the signed copy runs as a
/// linked device next to the official app, so the official app keeps
/// delivering notifications while the signed copy is the one being used.
///
/// The signed copy gets the ".mirsa" bundle-ID suffix and a "+" display
/// name, installs alongside the official app, and is linked from inside
/// the official app (WhatsApp / Telegram / Discord linked-device flow).
/// The option is per-project, off by default, and only offered for apps
/// whose bundle ID is in `supportedBundleIDs`.
enum LinkedDeviceNotifications {
    static let suffix = ".mirsa"

    /// Bundle IDs of apps that support being linked as a device.
    /// WhatsApp, Telegram and Discord only for now.
    static let supportedBundleIDs: Set<String> = [
        "net.whatsapp.WhatsApp",
        "ph.telegra.Telegraph",
        "com.hammerandchisel.discord"
    ]

    static func isSupported(_ bundleID: String) -> Bool { supportedBundleIDs.contains(bundleID) }

    /// The bundle ID the signed copy runs as: the effective bundle ID with
    /// the ".mirsa" suffix (already-suffixed IDs are left alone).
    static func linkedBundleID(for bundleID: String) -> String {
        bundleID.hasSuffix(suffix) ? bundleID : bundleID + suffix
    }

    /// Display name for the signed copy: the project name with a "+" suffix
    /// ("WhatsApp" -> "WhatsApp+"). The signer truncates display names to
    /// 100 characters, so a name already at the limit keeps no suffix.
    static func linkedDisplayName(for name: String) -> String {
        if name.hasSuffix("+") || name.count >= 100 { return name }
        return name + "+"
    }

    /// Everything needed to sign and link one copy. Identifiable by the
    /// linked bundle ID so the steps sheet can be presented with .sheet(item:).
    struct Plan: Equatable, Sendable, Identifiable {
        var id: String { linkedBundleID }
        let originalBundleID: String
        let linkedBundleID: String
        let originalName: String
        let linkedName: String
    }

    /// The plan for one signing attempt, or nil when the option is off or
    /// the app does not support linked devices. Support is decided on the
    /// app's own bundle ID; the linked ID/name follow the effective
    /// (possibly user-edited) project values.
    static func plan(for app: PersonalLibraryApp, effectiveBundleID: String, effectiveName: String, enabled: Bool) -> Plan? {
        guard enabled, isSupported(app.bundleID) else { return nil }
        return Plan(originalBundleID: app.bundleID,
                    linkedBundleID: linkedBundleID(for: effectiveBundleID),
                    originalName: effectiveName,
                    linkedName: linkedDisplayName(for: effectiveName))
    }

    // MARK: - Strings (five-language pattern)

    static var title: String {
        tr5("Notifications via the official app", "الإشعارات عبر الرسمي",
            de: "Benachrichtigungen über die offizielle App",
            ckb: "ئاگادارکردنەوە لە ڕێگەی ئەپی فەرمییەوە",
            kmr: "Agahdarî bi rêya appa fermî")
    }
    /// Exact Arabic wording from the spec.
    static var description: String {
        tr5("Keep the official app installed for notifications; this copy links to it as a linked device.",
            "خلي التطبيق الرسمي مثبّت للإشعارات، وهاد بينربط فيه كجهاز مرتبط",
            de: "Lass die offizielle App für Benachrichtigungen installiert; diese Kopie verbindet sich mit ihr als verknüpftes Gerät.",
            ckb: "ئەپی فەرمی بۆ ئاگادارکردنەوەکان دامەزراو بهێڵەرەوە؛ ئەم کۆپییە وەک ئامێرێکی بەستراو پەیوەندی پێوە دەکات.",
            kmr: "Appa fermî ji bo agahdariyan sazkirî bihêle; ev kopî wekî cîhazeke girêdayî pê ve girêdayî dibe.")
    }
    /// Exact Arabic wording from the spec.
    static var unsupportedNote: String {
        tr5("This app doesn't support linked devices.",
            "هالتطبيق ما بيدعم الأجهزة المرتبطة",
            de: "Diese App unterstützt keine verknüpften Geräte.",
            ckb: "ئەم ئەپە پشتگیری لە ئامێرە بەستراوەکان ناکات.",
            kmr: "Ev app cîhazên girêdayî piştgirî nake.")
    }
    static var stepsTitle: String {
        tr5("Link as a linked device", "ربط كجهاز مرتبط",
            de: "Als verknüpftes Gerät verbinden",
            ckb: "وەک ئامێرێکی بەستراو پەیوەندی بکە",
            kmr: "Wekî cîhazeke girêdayî girê bide")
    }
    static var stepsButton: String {
        tr5("Linking steps", "خطوات الربط",
            de: "Verknüpfungsschritte",
            ckb: "هەنگاوەکانی بەستن",
            kmr: "Gavên girêdanê")
    }
    static var shortcutButton: String {
        tr5("Install the shortcut", "ركّب الاختصار",
            de: "Kurzbefehl installieren",
            ckb: "کورتەبڕەکە دابمەزرێنە",
            kmr: "Kurtebirê saz bike")
    }
    /// The automation itself cannot be created by an app: Shortcuts has no
    /// URL-scheme way to create a personal automation (or a prefilled
    /// shortcut). The button opens the Shortcuts app and this note gives
    /// the manual recipe.
    static var shortcutManualNote: String {
        tr5("The automation is created in the Shortcuts app: Automation → + → App → When the official app is opened → Open the signed copy → turn off “Ask Before Running”.",
            "الأتمتة بتنعمل من تطبيق Shortcuts: أتمتة ← + ← التطبيق ← لما ينفتح التطبيق الرسمي ← افتح النسخة الموقّعة ← طفّي «اسأل قبل التشغيل».",
            de: "Die Automation wird in der Kurzbefehle-App erstellt: Automation → + → App → Wenn die offizielle App geöffnet wird → Signierte Kopie öffnen → „Vor Ausführen fragen“ deaktivieren.",
            ckb: "ئۆتۆمەیشنەکە لە ئەپی Shortcuts دروست دەکرێت: ئۆتۆمەیشن ← + ← ئەپ ← کاتێک ئەپی فەرمی دەکرێتەوە ← کۆپییە واژۆکراوەکە بکەرەوە ← «پێش جێبەجێکردن بپرسە» بکوژێنەرەوە.",
            kmr: "Otomatîk di appa Shortcuts de tê çêkirin: Otomatîk → + → App → Dema appa fermî tê vekirin → Kopiya îmzekirî veke → «Berî xebitandinê bipirse» vemirîne.")
    }
    static func stepOpenCopy(_ linkedName: String) -> String {
        tr5("Open the signed copy “\(linkedName)”", "افتح النسخة الموقّعة «\(linkedName)»",
            de: "Öffne die signierte Kopie „\(linkedName)“",
            ckb: "کۆپییە واژۆکراوەکە «\(linkedName)» بکەرەوە",
            kmr: "Kopiya îmzekirî «\(linkedName)» veke")
    }
    static var stepChooseLink: String {
        tr5("Choose “Link as a linked device”", "اختار «ربط كجهاز مرتبط»",
            de: "Wähle „Als verknüpftes Gerät verbinden“",
            ckb: "«وەک ئامێرێکی بەستراو پەیوەندی بکە» هەڵبژێرە",
            kmr: "«Wekî cîhazeke girêdayî girê bide» hilbijêre")
    }
    static func stepScanFromOfficial(_ originalName: String) -> String {
        tr5("Scan the code from the official app “\(originalName)”", "امسح الكود من التطبيق الرسمي «\(originalName)»",
            de: "Scanne den Code aus der offiziellen App „\(originalName)“",
            ckb: "کۆدەکە لە ئەپی فەرمی «\(originalName)» بسکەن بکە",
            kmr: "Kodê ji appa fermî «\(originalName)» bişopîne")
    }
}

/// Post-install steps sheet for a linked-device copy: open the signed copy,
/// link it as a device, scan the code from the official app, and install
/// the Shortcuts automation that opens the signed copy whenever the
/// official app opens.
struct LinkedDeviceStepsView: View {
    let plan: LinkedDeviceNotifications.Plan
    @Environment(\.dismiss) private var dismiss

    private var steps: [String] {
        [LinkedDeviceNotifications.stepOpenCopy(plan.linkedName),
         LinkedDeviceNotifications.stepChooseLink,
         LinkedDeviceNotifications.stepScanFromOfficial(plan.originalName)]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(LinkedDeviceNotifications.description)
                        .font(.subheadline).foregroundStyle(MirsaPalette.textSecondary)
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .top, spacing: 12) {
                                Text("\(index + 1)")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(width: 28, height: 28)
                                    .background(LCPalette.pill, in: Circle())
                                Text(step).font(.subheadline)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    Button {
                        // shortcuts:// opens the Shortcuts app. There is no
                        // URL-scheme way to create a personal automation or
                        // a prefilled shortcut, so the recipe below is manual.
                        if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
                    } label: {
                        Label(LinkedDeviceNotifications.shortcutButton, systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("linked-device-install-shortcut")
                    Text(LinkedDeviceNotifications.shortcutManualNote)
                        .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                }
                .padding()
            }
            .navigationTitle(LinkedDeviceNotifications.stepsTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(personalText("Done", "تم")) { dismiss() }
                }
            }
        }
    }
}
