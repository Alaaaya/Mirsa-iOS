import SwiftUI
import UIKit

enum MirsaHandoffCopy {
    static var title: String {
        tr5("Link Mirsa with a-Shell", "ربط مرسى مع a-Shell",
            de: "Mirsa mit a-Shell verknüpfen", ckb: "بەستنی مرسى بە a-Shell", kmr: "Mirsa bi a-Shell ve girê bide")
    }
    static var explanation: String {
        tr5("a-Shell wants to give Mirsa its pairing file and certificate key so it can renew itself every 6 days. Only approve if you just ran the renewal command in a-Shell.",
            "a-Shell بدو يعطي مرسى ملف الاقتران ومفتاح الشهادة، لحتى يقدر يجدد حالو لحالو كل 6 أيام. وافق بس إذا إنت هلق شغّلت أمر التجديد بـ a-Shell.",
            de: "a-Shell möchte Mirsa seine Kopplungsdatei und den Zertifikatsschlüssel geben, damit es sich alle 6 Tage erneuern kann. Stimme nur zu, wenn du gerade den Erneuerungsbefehl in a-Shell ausgeführt hast.",
            ckb: "a-Shell دەیەوێت فایلی هاوتاکردن و کلیلی بڕوانامەکەی بدات بە مرسى، بۆ ئەوەی هەر 6 ڕۆژ جارێک خۆی نوێ بکاتەوە. تەنها کاتێک ڕازی بە کە ئێستا فەرمانی نوێکردنەوەت لە a-Shell جێبەجێ کردووە.",
            kmr: "a-Shell dixwaze pelê cotkirinê û mifteya sertîfîkayê bide Mirsa, da ku her 6 rojan xwe nû bike. Tenê razî bibe heke te niha fermana nûkirinê di a-Shell de xebitandiye.")
    }
    static var warning: String {
        tr5("If you decline, you must manually renew Mirsa from a-Shell every 7 days, otherwise it will stop working.",
            "إذا رفضت، لازم تجدد مرسى من a-Shell كل 7 أيام بإيدك، وإلا بيوقف.",
            de: "Wenn du ablehnst, musst du Mirsa alle 7 Tage manuell über a-Shell erneuern, sonst funktioniert es nicht mehr.",
            ckb: "ئەگەر ڕەت بکەیتەوە، دەبێت هەر 7 ڕۆژ جارێک خۆت بە دەستی لە a-Shell مرسى نوێ بکەیتەوە، ئەگەرنا لە کار دەکەوێت.",
            kmr: "Heke tu red bikî, divê tu her 7 rojan Mirsa ji a-Shell bi destê xwe nû bikî, nexwe ew ê êdî nexebite.")
    }
    static var refusal: String {
        tr5("Automatic renewal is not enabled. Renew from a-Shell or run the linking command again.",
            "التجديد التلقائي مو مفعّل، جدّد من a-Shell أو شغّل أمر الربط مرة تانية",
            de: "Die automatische Erneuerung ist nicht aktiviert. Erneuere über a-Shell oder führe den Verknüpfungsbefehl erneut aus.",
            ckb: "نوێکردنەوەی خۆکار چالاک نییە. لە a-Shell نوێی بکەرەوە یان فەرمانی بەستنەوە دووبارە جێبەجێ بکە.",
            kmr: "Nûkirina otomatîk ne çalak e. Ji a-Shell nû bike an fermana girêdanê careke din bixebitîne.")
    }
    static var approve: String { tr5("Approve", "موافق", de: "Zustimmen", ckb: "ڕازیم", kmr: "Razî me") }
    static var decline: String { tr5("No", "لا", de: "Nein", ckb: "نەخێر", kmr: "Na") }
    static var revoke: String {
        tr5("Revoke automatic renewal link", "إلغاء ربط التجديد التلقائي",
            de: "Verknüpfung zur automatischen Erneuerung widerrufen",
            ckb: "بەستەری نوێکردنەوەی خۆکار هەڵبوەشێنەوە", kmr: "Girêdana nûkirina otomatîk betal bike")
    }
}

// No receiver/producer adapter can populate this presenter in this candidate.
@MainActor
final class MirsaHandoffPresentation: ObservableObject {
    static let shared = MirsaHandoffPresentation()
    @Published private(set) var pending: MirsaHandoffPending?
    private let policy = MirsaHandoffConsentPolicy()
    private init() {}
    func dismiss() { policy.deny(); pending = nil }
    func revoke() { policy.revoke(); pending = nil }
    func invalidate() { policy.environment(active: false, protectedDataAvailable: false); pending = nil }
}

struct MirsaHandoffConsentSheet: View {
    @ObservedObject var presentation: MirsaHandoffPresentation
    @Environment(\.scenePhase) private var phase
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "link").font(.largeTitle).foregroundStyle(.purple)
                    .accessibilityHidden(true)
                Text(MirsaHandoffCopy.title).font(MirsaFont.sheetTitle)
                Text(MirsaHandoffCopy.explanation).fixedSize(horizontal: false, vertical: true)
                Text(MirsaHandoffCopy.warning).font(.callout).fixedSize(horizontal: false, vertical: true)
                Text(MirsaNativeRefresh.statusMessage).font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                Button(MirsaHandoffCopy.approve) {}.buttonStyle(.borderedProminent)
                    .tint(.purple).disabled(true) // No runtime authority or importer exists.
                Button(MirsaHandoffCopy.decline, role: .cancel) { presentation.dismiss() }
                Text(MirsaHandoffCopy.refusal).font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
        .background(MirsaPalette.sheet)
        .onDisappear { presentation.dismiss() }
        .onChange(of: phase) { _, next in if next != .active { presentation.invalidate() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            presentation.invalidate()
        }
    }
}

struct MirsaHandoffDisabledPresentation: ViewModifier {
    @ObservedObject private var presentation = MirsaHandoffPresentation.shared
    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { presentation.pending }, set: { _ in presentation.dismiss() })) { _ in
            MirsaHandoffConsentSheet(presentation: presentation).mirsaSheetBackground()
        }
    }
}
