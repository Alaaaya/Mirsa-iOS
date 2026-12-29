import SwiftUI

enum BulkRenewCopy {
    static var title: String {
        tr5("Bulk renew", "التجديد الجماعي",
            de: "Sammelerneuerung", ckb: "نوێکردنەوەی کۆمەڵ", kmr: "Nûkirina komî")
    }
    static var action: String {
        tr5("Renew all installed apps", "جدّد كل التطبيقات المثبّتة",
            de: "Alle installierten Apps erneuern", ckb: "هەموو ئەپە دامەزراوەکان نوێ بکەرەوە", kmr: "Hemû sepanên sazkirî nû bike")
    }
    static var explanation: String {
        tr5("Renews every installed real app in one run, then reads each app’s embedded.mobileprovision to confirm the new expiry.",
            "يجدّد كل التطبيقات الحقيقية المثبّتة مرة وحدة، وبعدين يقرأ embedded.mobileprovision لكل تطبيق ليتأكد من تاريخ الانتهاء الجديد.",
            de: "Erneuert jede installierte echte App in einem Durchgang und liest danach embedded.mobileprovision, um das neue Ablaufdatum zu bestätigen.",
            ckb: "هەموو ئەپە ڕاستەقینە دامەزراوەکان بە یەک جار نوێ دەکاتەوە، پاشان embedded.mobileprovisionی هەر ئەپێک دەخوێنێتەوە بۆ پشتڕاستکردنەوەی بەرواری نوێ.",
            kmr: "Hemû sepanên rastîn ên sazkirî di carekê de nû dike, paşê embedded.mobileprovision ya her sepanê dixwîne da ku dîroka nû piştrast bike.")
    }
    static var empty: String {
        tr5("There are no installed real apps to renew.",
            "ما في تطبيقات حقيقية مثبّتة للتجديد.",
            de: "Es gibt keine installierten echten Apps zum Erneuern.",
            ckb: "هیچ ئەپێکی ڕاستەقینەی دامەزراو بۆ نوێکردنەوە نییە.",
            kmr: "Tu sepana rastîn a sazkirî ji bo nûkirinê tune.")
    }
    static var waiting: String {
        tr5("Waiting", "بالانتظار", de: "Wartet", ckb: "چاوەڕوان", kmr: "Li bendê")
    }
    static var renewing: String {
        tr5("Renewing…", "عم يتجدّد…", de: "Wird erneuert…", ckb: "نوێ دەکرێتەوە…", kmr: "Tê nûkirin…")
    }
    static var verifying: String {
        tr5("Checking expiry…", "عم يتأكد من تاريخ الانتهاء…",
            de: "Ablaufdatum wird geprüft…", ckb: "بەرواری بەسەرچوون دەپشکنرێت…", kmr: "Dîroka bidawîbûnê tê kontrolkirin…")
    }
    static func renewedUntil(_ date: Date) -> String {
        tr5("Renewed until ", "تجدّد لحد ", de: "Erneuert bis ", ckb: "نوێکرایەوە تا ", kmr: "Hat nûkirin heta ")
            + date.formatted(date: .abbreviated, time: .shortened)
    }
    static var start: String {
        tr5("Start bulk renew", "ابدأ التجديد الجماعي",
            de: "Sammelerneuerung starten", ckb: "دەستپێکردنی نوێکردنەوەی کۆمەڵ", kmr: "Nûkirina komî dest pê bike")
    }
    static func summary(ok: Int, failed: Int) -> String {
        if failed == 0 {
            return tr5("All \(ok) apps renewed and verified.",
                       "تجدّدت كل التطبيقات (\(ok)) وتم التحقق منها.",
                       de: "Alle \(ok) Apps wurden erneuert und bestätigt.",
                       ckb: "هەموو \(ok) ئەپەکان نوێکرانەوە و پشتڕاستکرانەوە.",
                       kmr: "Hemû \(ok) sepan hatin nûkirin û piştrastkirin.")
        }
        return tr5("\(ok) renewed, \(failed) failed. Failed apps were not marked as renewed.",
                   "\(ok) تجدّد، \(failed) فشل. التطبيقات اللي فشلت ما انحسبت متجددة.",
                   de: "\(ok) erneuert, \(failed) fehlgeschlagen. Fehlgeschlagene Apps gelten nicht als erneuert.",
                   ckb: "\(ok) نوێکرانەوە، \(failed) سەرنەکەوت. ئەپە سەرنەکەوتووەکان وەک نوێکراو نیشان نەدران.",
                   kmr: "\(ok) hatin nûkirin, \(failed) têk çûn. Sepanên têkçûyî wek nûkirî nehatin nîşankirin.")
    }
}

enum BulkRenewItemState: Equatable {
    case waiting
    case renewing
    case verifying
    case succeeded(Date)
    case failed(String)
}

struct BulkRenewItem: Identifiable, Equatable {
    var id: String
    var name: String
    var state: BulkRenewItemState
}

struct BulkRenewSheet: View {
    @ObservedObject var store: AppsStore
    let vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(BulkRenewCopy.explanation)
                        .font(.subheadline)
                        .foregroundStyle(MirsaPalette.textPrimary.opacity(0.75))
                    Button {
                        Task { await store.bulkRenewAll(vm: vm) }
                    } label: {
                        Label(BulkRenewCopy.start, systemImage: "arrow.clockwise.circle")
                    }
                    .disabled(store.bulkRenewRunning || store.realApps.isEmpty || store.busy != nil)
                    .accessibilityIdentifier("bulk-renew-start")
                }
                if store.realApps.isEmpty && store.bulkRenewItems.isEmpty {
                    Text(BulkRenewCopy.empty).foregroundStyle(.secondary)
                }
                if !store.bulkRenewItems.isEmpty {
                    Section {
                        ForEach(store.bulkRenewItems) { item in
                            BulkRenewRow(item: item)
                        }
                    } footer: {
                        if !store.bulkRenewRunning, !store.bulkRenewItems.isEmpty {
                            Text(BulkRenewCopy.summary(ok: store.bulkRenewSucceededCount, failed: store.bulkRenewFailedCount))
                        }
                    }
                }
            }
            .listRowBackground(MirsaPalette.row)
            .mirsaScreen()
            .navigationTitle(BulkRenewCopy.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.t("settings.done")) { dismiss() }
                        .disabled(store.bulkRenewRunning)
                }
            }
        }
        .accessibilityIdentifier("bulk-renew-sheet")
    }
}

private struct BulkRenewRow: View {
    let item: BulkRenewItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.body.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityIdentifier("bulk-renew-row-\(item.id)")
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch item.state {
        case .waiting: return "clock"
        case .renewing, .verifying: return "arrow.clockwise"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    private var color: Color {
        switch item.state {
        case .waiting: return .secondary
        case .renewing, .verifying: return MirsaPalette.textPrimary
        case .succeeded: return .green
        case .failed: return .red
        }
    }

    private var detail: String {
        switch item.state {
        case .waiting: return BulkRenewCopy.waiting
        case .renewing: return BulkRenewCopy.renewing
        case .verifying: return BulkRenewCopy.verifying
        case .succeeded(let date): return BulkRenewCopy.renewedUntil(date)
        case .failed(let reason): return reason
        }
    }
}
