import SwiftUI
import UIKit

// Existing installed-lineage guide, updated in place. No generated shortcut or VPN cleanup claim.
private enum DailyRenewalCopy {
    static var title: String { tr5("Daily refresh shortcut", "شورتكت التجديد اليومي", de: "Kurzbefehl zur täglichen Erneuerung", ckb: "شۆرتکەتی نوێکردنەوەی ڕۆژانە", kmr: "Kurteriya nûkirina rojane") }
    static var intro: String { tr5("Use the existing Renew All Apps action for apps and Mirsa. It opens Mirsa and needs the foreground. Mirsa renews itself last and iOS closes it when done; reopen Mirsa to see its result.", "استخدم نفس إجراء جدد كل التطبيقات للتطبيقات ومرسى. بيفتح مرسى وبيحتاج يضل بالواجهة. مرسى بيجدّد حالو بالآخر وiOS بيسكّرو لما يخلص؛ افتح مرسى لتشوف النتيجة.", de: "Dieselbe Aktion Renew All Apps erneuert Apps und Mirsa im Vordergrund. Mirsa erneuert sich zuletzt und iOS schließt es danach; Mirsa erneut öffnen, um das Ergebnis zu sehen.", ckb: "هەمان کرداری Renew All Apps بۆ ئەپەکان و میرسا بەکاربهێنە. میرسا دەکاتەوە و پێویستی بە پێشەوەی شاشەیە. میرسا لە کۆتاییدا خۆی نوێ دەکاتەوە و iOS دایدەخات؛ میرسا بکەرەوە بۆ بینینی ئەنجام.", kmr: "Heman çalakiya Renew All Apps ji bo sepanan û Mirsa bi kar bîne. Mirsa vedike û divê li pêş ekranê bimîne. Mirsa herî dawî xwe nû dike û iOS wê digire; ji bo encamê Mirsa veke.") }
    static var shortcut: String { tr5("The shortcut", "الشورتكت", de: "Der Kurzbefehl", ckb: "شۆرتکەتەکە", kmr: "Kurterî") }
    static var s1: String { tr5("Set VPN, Connect, LocalDevVPN", "Set VPN، بعدين Connect، واختار LocalDevVPN", de: "Set VPN, Connect, LocalDevVPN auswählen", ckb: "Set VPN، پاشان Connect و LocalDevVPN هەڵبژێرە", kmr: "Set VPN, Connect, LocalDevVPN hilbijêre") }
    static var s2: String { tr5("Wait 3 seconds", "انتظر 3 ثواني", de: "3 Sekunden warten", ckb: "3 چرکە چاوەڕێ بکە", kmr: "3 çirkeyan bisekine") }
    static var s3: String { tr5("Set VPN, Connect, LocalDevVPN again. Starting a connection does not prove the tunnel is ready.", "كرر Set VPN وConnect مع LocalDevVPN. بدء الاتصال مو دليل إن النفق صار جاهز.", de: "Set VPN, Connect, LocalDevVPN wiederholen. Der Verbindungsstart bestätigt noch keinen fertigen Tunnel.", ckb: "دووبارە Set VPN و Connect بۆ LocalDevVPN. دەستپێکردنی پەیوەندی بەڵگەی ئامادەبوونی تونێل نییە.", kmr: "Set VPN, Connect, LocalDevVPN dubare bike. Destpêka girêdanê nayê wê wateyê ku tunel amade ye.") }
    static var s5: String { tr5("Mirsa, Renew All Apps. Keep Mirsa open. If Mirsa closes at the end, that is its own renewal landing; reopen it to read the result.", "مرسى، جدد كل التطبيقات. خلي مرسى مفتوح. إذا تسكّر مرسى بالآخر، هاد تجديدو لحالو عم ينزل؛ افتحو لتقرأ النتيجة.", de: "Mirsa, Renew All Apps. Mirsa offen halten. Schließt sich Mirsa am Ende, wird gerade seine eigene Erneuerung installiert; erneut öffnen und Ergebnis lesen.", ckb: "Mirsa، Renew All Apps. میرسا کراوە بهێڵەوە. ئەگەر میرسا لە کۆتاییدا داخرا، ئەوە نوێکردنەوەی خۆیەتی؛ بیکەرەوە و ئەنجامەکە بخوێنەوە.", kmr: "Mirsa, Renew All Apps. Mirsa vekirî bihêle. Heke Mirsa di dawiyê de bê girtin, ew nûkirina wê bi xwe ye; dîsa veke û encamê bixwîne.") }
    static var s6: String { tr5("A 30-second wait is optional. It does not confirm completion.", "انتظار 30 ثانية اختياري، وما بيأكد إن العملية خلصت.", de: "Optional 30 Sekunden warten. Das bestätigt keinen Abschluss.", ckb: "چاوەڕوانی 30 چرکە هەڵبژاردەییە؛ تەواوبوون نایسەلمێنێت.", kmr: "Li bendê mayîna 30 çirkeyan vebijarkî ye. Ev temambûnê piştrast nake.") }
    static var s7: String { tr5("After checking the result, disconnect LocalDevVPN yourself. Automatic VPN cleanup is not guaranteed.", "بعد ما تتأكد من النتيجة، افصل LocalDevVPN بإيدك. فصل الـVPN تلقائياً مو مضمون.", de: "Nach Prüfung des Ergebnisses LocalDevVPN selbst trennen. Automatisches Trennen ist nicht garantiert.", ckb: "دوای پشکنینی ئەنجام، خۆت LocalDevVPN دابخە. داخستنی خۆکاری VPN مسۆگەر نییە.", kmr: "Piştî kontrola encamê, LocalDevVPN bi xwe qut bike. Qutkirina xweser a VPN ne misoger e.") }
    static var automation: String { tr5("Daily automation", "الأتمتة اليومية", de: "Tägliche Automation", ckb: "ئۆتۆماسیۆنی ڕۆژانە", kmr: "Otomasyona rojane") }
    static var a1: String { tr5("Shortcuts, Automation, Add, Time of Day, 3:00 AM, Daily. Select this shortcut.", "Shortcuts، بعدين Automation، إضافة، Time of Day، الساعة 3 الصبح، Daily. اختار هالشورتكت.", de: "Shortcuts, Automation, Hinzufügen, Tageszeit, 03:00, Täglich. Diesen Kurzbefehl wählen.", ckb: "Shortcuts، Automation، زیادکردن، کاتی ڕۆژ، 3ی بەیانی، ڕۆژانە. ئەم شۆرتکەتە هەڵبژێرە.", kmr: "Shortcuts, Automation, Zêde bike, Dema rojê, 03:00, Rojane. Vê kurteriyê hilbijêre.") }
    static var a2: String { tr5("This is a schedule, not a guarantee of unattended renewal. iOS may require unlocking and opening Mirsa. Test manually first and check the result; a notification or elapsed wait is not proof of success.", "هاد موعد تشغيل، مو ضمان تجديد لحالو. ممكن iOS يطلب فتح القفل وفتح مرسى. جرّب بإيدك أول شي وتأكد من النتيجة؛ الإشعار أو انتهاء الانتظار مو دليل نجاح.", de: "Die Uhrzeit garantiert keine unbeaufsichtigte Erneuerung. iOS kann Entsperren und Öffnen von Mirsa verlangen. Zuerst manuell testen und Ergebnis prüfen; Benachrichtigung oder Wartezeit beweisen keinen Erfolg.", ckb: "ئەمە خشتەی کاتە، نەک گەرەنتی نوێکردنەوەی بێ چاودێری. iOS ڕەنگە داوای کردنەوەی قفڵ و میرسا بکات. سەرەتا بە دەستی تاقی بکەوە و ئەنجام بپشکنە؛ ئاگادارکردنەوە یان چاوەڕوانی بەڵگەی سەرکەوتن نییە.", kmr: "Ev demname ye, ne garantiya nûkirina bê çavdêrî. iOS dikare vekirina kilîtê û Mirsa bixwaze. Pêşî bi destan biceribîne û encamê kontrol bike; agahdarî an derbasbûna demê ne delîla serkeftinê ye.") }
    static var open: String { tr5("Open Shortcuts app", "افتح تطبيق Shortcuts", de: "Shortcuts öffnen", ckb: "Shortcuts بکەرەوە", kmr: "Shortcuts veke") }
    static var copied: String { tr5("Copied", "اننسخ", de: "Kopiert", ckb: "کۆپی کرا", kmr: "Hat kopîkirin") }
    static var copy: String { tr5("Copy the steps", "انسخ الخطوات", de: "Schritte kopieren", ckb: "هەنگاوەکان کۆپی بکە", kmr: "Gavan kopî bike") }
    static var tryNow: String { tr5("Try renewing now", "جرّب التجديد هلق", de: "Jetzt Erneuerung testen", ckb: "ئێستا نوێکردنەوە تاقی بکەرەوە", kmr: "Niha nûkirinê biceribîne") }
    static var steps: [String] { [s1, s2, s3, s2, s5, s6, s7] }
}

struct DailyRefreshShortcutSheet: View {
    @EnvironmentObject var vm: AppViewModel
    @ObservedObject var store: AppsStore
    @Environment(\.dismiss) private var dismiss
    @State private var resultText: String?
    @State private var copied = false
    @State private var running = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(DailyRenewalCopy.intro).font(.subheadline).foregroundStyle(.secondary)
                    Text(MirsaNativeRefresh.statusMessage).font(.footnote).foregroundStyle(.orange)
                    Group {
                        Text(DailyRenewalCopy.shortcut).font(.headline)
                        ForEach(Array(DailyRenewalCopy.steps.enumerated()), id: \.offset) { index, text in
                            step(index + 1, text)
                        }
                    }
                    Group {
                        Text(DailyRenewalCopy.automation).font(.headline)
                        step(1, DailyRenewalCopy.a1)
                        Text(DailyRenewalCopy.a2).font(.caption).foregroundStyle(.secondary)
                    }
                    Group {
                        Button(DailyRenewalCopy.open) {
                            if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
                        }
                        .buttonStyle(.borderedProminent)
                        Button(copied ? DailyRenewalCopy.copied : DailyRenewalCopy.copy) {
                            UIPasteboard.general.string = recipeText
                            copied = true
                        }
                        .buttonStyle(.bordered)
                        Button(DailyRenewalCopy.tryNow) {
                            running = true
                            Task {
                                let result = await MirsaRenewalCoordinator.run(store: store, vm: vm)
                                resultText = result.message
                                running = false
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(running)
                    }
                    if let resultText {
                        Text(resultText).font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                            .background(MirsaPalette.row, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding()
            }
            .navigationTitle(DailyRenewalCopy.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L.t("settings.done")) { dismiss() } } }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(.caption.weight(.bold))
                .frame(width: 22, height: 22)
                .background(.tint, in: Circle()).foregroundStyle(.white)
            Text(text).font(.subheadline)
        }
    }

    private var recipeText: String {
        ([DailyRenewalCopy.title, DailyRenewalCopy.intro, MirsaNativeRefresh.statusMessage]
         + DailyRenewalCopy.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }
         + [DailyRenewalCopy.automation, DailyRenewalCopy.a1, DailyRenewalCopy.a2])
            .joined(separator: "\n")
    }
}
