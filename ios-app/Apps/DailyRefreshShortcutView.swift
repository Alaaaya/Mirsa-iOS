import SwiftUI

// Add the base shortcut before its separately shared sunrise automation.
private enum DailyRenewalCopy {
    static let baseURL = URL(string: "https://www.icloud.com/shortcuts/9969c57fc21f44edbe8de4f7f630424b")!
    static let automationURL = URL(string: "https://www.icloud.com/shortcuts/c1c2ad3bca324d69a47ab65fc51d365d")!
    static var title: String { tr5("Daily refresh shortcut", "شورتكت التجديد اليومي", de: "Kurzbefehl zur täglichen Erneuerung", ckb: "شۆرتکەتی نوێکردنەوەی ڕۆژانە", kmr: "Kurteriya nûkirina rojane") }
    static var addBase: String { tr5("1. Add renewal shortcut", "١. ضيف شورتكت التجديد", de: "1. Erneuerungs-Kurzbefehl hinzufügen", ckb: "١. شۆرتکەتی نوێکردنەوە زیاد بکە", kmr: "1. Kurteriya nûkirinê zêde bike") }
    static var addAutomation: String { tr5("2. Add sunrise automation", "٢. ضيف أتمتة الشروق", de: "2. Automation bei Sonnenaufgang hinzufügen", ckb: "٢. ئۆتۆماسیۆنی هەڵاتنی خۆر زیاد بکە", kmr: "2. Otomasyona hilatina rojê zêde bike") }
    static var setup: String { tr5("Add “تحديث مرسى والتطبيقات” first. When importing, select your LocalDevVPN and Mirsa actions if asked, then test the shortcut manually.", "ضيف «تحديث مرسى والتطبيقات» أول. وقت الإضافة، اختار LocalDevVPN وإجراء مرسى تبع جهازك إذا طلب منك، وجرّب الشورتكت بإيدك.", de: "Zuerst „تحديث مرسى والتطبيقات“ hinzufügen. Beim Import bei Bedarf die eigenen LocalDevVPN- und Mirsa-Aktionen auswählen, dann den Kurzbefehl manuell testen.", ckb: "سەرەتا «تحديث مرسى والتطبيقات» زیاد بکە. لە کاتی زیادکردندا، ئەگەر داواکرا LocalDevVPN و کرداری میرسای ئامێرەکەت هەڵبژێرە، پاشان شۆرتکەتەکە بە دەستی تاقی بکەرەوە.", kmr: "Pêşî «تحديث مرسى والتطبيقات» zêde bike. Dema têxistinê, heke were xwestin, LocalDevVPN û çalakiya Mirsa ya amûra xwe hilbijêre, paşê kurteriyê bi destan biceribîne.") }
    static var automation: String { tr5("Then add the sunrise automation. It runs the first shortcut; check its schedule and finish setup in Shortcuts if needed.", "بعدين ضيف أتمتة الشروق. بتشغّل الشورتكت الأول؛ تأكد من موعدها وكمّل إعدادها بتطبيق Shortcuts إذا لزم.", de: "Danach die Automation bei Sonnenaufgang hinzufügen. Sie führt den ersten Kurzbefehl aus; Zeitplan prüfen und Einrichtung bei Bedarf in Kurzbefehle abschließen.", ckb: "پاشان ئۆتۆماسیۆنی هەڵاتنی خۆر زیاد بکە. شۆرتکەتی یەکەم جێبەجێ دەکات؛ کاتەکەی بپشکنە و ئەگەر پێویست بوو ڕێکخستنەکەی لە Shortcuts تەواو بکە.", kmr: "Paşê otomasyona hilatina rojê zêde bike. Ew kurteriya yekem dimeşîne; demnameya wê kontrol bike û heke pêwîst be sazkirinê di Shortcuts de temam bike.") }
    static var runtime: String { tr5("Use Wi-Fi and keep Mirsa in the foreground. Apps renew first, then Mirsa. Reopen it to check the result. Automatic VPN disconnection is not guaranteed.", "خليك عالوايفاي وخلي مرسى بالواجهة. التطبيقات بتتجدّد أول ومرسى بالآخر. افتحو من جديد لتتأكد من النتيجة. فصل الـVPN تلقائياً مو مضمون.", de: "WLAN nutzen und Mirsa im Vordergrund lassen. Zuerst werden die Apps erneuert, dann Mirsa. Danach erneut öffnen und das Ergebnis prüfen. Automatisches Trennen des VPN ist nicht garantiert.", ckb: "Wi-Fi بەکاربهێنە و میرسا لە پێشەوە بهێڵەوە. سەرەتا ئەپەکان نوێ دەکرێنەوە، پاشان میرسا. دووبارە بیکەرەوە بۆ پشکنینی ئەنجام. پچڕانی خۆکاری VPN مسۆگەر نییە.", kmr: "Wi-Fi bi kar bîne û Mirsa li pêş bihêle. Pêşî sepan tên nûkirin, paşê Mirsa. Ji bo kontrolkirina encamê wê dîsa veke. Qutkirina xweser a VPN ne misoger e.") }
}

struct DailyRefreshShortcutSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Link(destination: DailyRenewalCopy.baseURL) {
                        Label(DailyRenewalCopy.addBase, systemImage: "plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("daily-renewal-add-base")
                    Text(DailyRenewalCopy.setup).font(.subheadline).foregroundStyle(MirsaPalette.textSecondary)
                    Link(destination: DailyRenewalCopy.automationURL) {
                        Label(DailyRenewalCopy.addAutomation, systemImage: "sunrise")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("daily-renewal-add-automation")
                    Text(DailyRenewalCopy.automation).font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                    Text(DailyRenewalCopy.runtime).font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                }
                .padding()
            }
            .navigationTitle(DailyRenewalCopy.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L.t("settings.done")) { dismiss() } } }
        }
    }
}
