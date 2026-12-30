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
    /// Short label for the compact button beside the search field.
    static var shortAction: String {
        tr5("Renew all", "جدّد الكل", de: "Alle erneuern", ckb: "هەموو نوێ بکە", kmr: "Hemû nû bike")
    }
    static var explanation: String {
        tr5("Renews every installed real app in one run, then confirms each app through installation_proxy. The new expiry comes from the installed profile when readable, otherwise from the profile Mirsa signed and installed.",
            "يجدّد كل التطبيقات الحقيقية المثبّتة مرة وحدة، وبعدين يتأكد من كل تطبيق عبر installation_proxy. تاريخ الانتهاء الجديد بيجي من بروفايل التطبيق المثبّت إذا كان مقروء، وإلا من البروفايل اللي وقّعته ونصّبته مرسى.",
            de: "Erneuert jede installierte echte App in einem Durchgang und bestätigt danach jede App über installation_proxy. Das neue Ablaufdatum kommt aus dem installierten Profil, wenn es lesbar ist, sonst aus dem von Mirsa signierten und installierten Profil.",
            ckb: "هەموو ئەپە ڕاستەقینە دامەزراوەکان بە یەک جار نوێ دەکاتەوە، پاشان هەر ئەپێک لە ڕێگەی installation_proxy پشتڕاست دەکاتەوە. بەرواری نوێ لە پرۆفایلی دامەزراوەکەوە دێت ئەگەر بخوێندرێتەوە، ئەگەر نا لەو پرۆفایلەی کە Mirsa واژووی کردووە و دامەزراندوویەتی.",
            kmr: "Hemû sepanên rastîn ên sazkirî di carekê de nû dike, paşê her sepanek bi installation_proxy piştrast dike. Dîroka nû ji profîla sazkirî tê heke bê xwendin, heke na ji profîla ku Mirsa îmze kiriye û saz kiriye.")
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

    /// Reason text for one failed row. Verification failures arrive as codes so
    /// the specific reason is always shown, never only the counts.
    static func failureText(_ failure: ExpiryVerificationFailure) -> String {
        switch failure {
        case .device(let reason):
            return reason
        case .notInstalled:
            return tr5("The app is not installed on this iPhone after the renewal.",
                       "التطبيق مش موجود على الآيفون بعد التجديد.",
                       de: "Die App ist nach der Erneuerung nicht auf diesem iPhone installiert.",
                       ckb: "ئەپەکە دوای نوێکردنەوە لەم ئایفۆنەدا دانەمەزراوە.",
                       kmr: "Sepan piştî nûkirinê li vî iPhone-ê ne hatî sazkirin.")
        case .noSignedExpiry:
            return tr5("Could not confirm the new expiry: the installed profile is unreadable and the signed profile reported no expiry date.",
                       "ما قدرنا نتأكد من تاريخ الانتهاء الجديد: بروفايل التطبيق المثبّت مو مقروء وبروفايل التوقيع ما رجّع تاريخ.",
                       de: "Das neue Ablaufdatum konnte nicht bestätigt werden: Das installierte Profil ist nicht lesbar und das signierte Profil meldete kein Ablaufdatum.",
                       ckb: "نەتوانرا بەرواری بەسەرچوونی نوێ پشتڕاست بکرێتەوە: پرۆفایلی دامەزراو ناخوێندرێتەوە و پرۆفایلی واژووکراو هیچ بەروارێکی نەداوە.",
                       kmr: "Dîroka bidawîbûna nû nehat piştrast kirin: profîla sazkirî nayê xwendin û profîla îmzekirî tu dîrok nedaye.")
        case .expiredOrInvalid(let reason):
            return reason
        }
    }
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
                        if !store.bulkRenewItems.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                if store.bulkRenewRunning {
                                    Text(BulkRenewCopy.summary(ok: store.bulkRenewSucceededCount,
                                                               failed: store.bulkRenewFailedCount))
                                } else {
                                    Text(BulkRenewCopy.summary(ok: store.bulkRenewSucceededCount,
                                                               failed: store.bulkRenewFailedCount))
                                    ForEach(store.bulkRenewFailureDetails, id: \.self) { line in
                                        Text(line)
                                            .foregroundStyle(MirsaPalette.danger)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            .accessibilityIdentifier("bulk-renew-summary")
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
        // Stay open while rows are renewing: closing mid-run hid the per-row reasons.
        .interactiveDismissDisabled(store.bulkRenewRunning)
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
