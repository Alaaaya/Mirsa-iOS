import Foundation

enum MirsaTokenHandoffStrings {
    static var title: String { tr5("Receive session", "استلام الجلسة", de: "Sitzung empfangen", ckb: "وەرگرتنی دانیشتن", kmr: "Danişînê bistîne") }
    static var compare: String { tr5("Every group matches", "كل المجموعات متطابقة", de: "Alle Gruppen stimmen überein", ckb: "هەموو گرووپەکان یەکسانن", kmr: "Hemû kom hev in") }
    static var reject: String { tr5("Cancel transfer", "إلغاء النقل", de: "Übertragung abbrechen", ckb: "هەڵوەشاندنەوەی گواستنەوە", kmr: "Veguhastinê betal bike") }
    static var close: String { tr5("Close", "إغلاق", de: "Schließen", ckb: "داخستن", kmr: "Bigire") }
    static var introduction: String {
        tr5("Transfer a short-lived encrypted handoff from a-Shell without sending a password. Keep both apps available to compare the complete security code.",
            "انقل الجلسة من a-Shell بنقل مشفّر قصير الصلاحية وبدون إرسال كلمة مرور. خلّي التطبيقين جاهزين لمقارنة رمز الأمان كاملًا.",
            de: "Empfange eine kurzlebige verschlüsselte Übergabe von a-Shell ohne Passwortübertragung. Halte beide Apps zum Vergleich des vollständigen Sicherheitscodes bereit.",
            ckb: "گواستنەوەیەکی ڕەمزکراوی کورتخایەن لە a-Shell وەربگرە بەبێ ناردنی وشەی نهێنی. هەردوو ئەپەکە ئامادە بن بۆ بەراوردکردنی تەواوی کۆدی پاراستن.",
            kmr: "Veguhastineke şîfrekirî ya demkurt ji a-Shell bistîne bê şandina şîfreyê. Her du sepanan ji bo berhevkirina tevahiya koda ewlehiyê amade bihêle.")
    }
    static func translate(_ english: String, arabic: String) -> String {
        let translations: [String: (String, String, String)] = [
            "The secure transfer could not complete. Your previous account was not deleted. Reopen Mirsa and start receiving again.": (
                "Die sichere Übertragung konnte nicht abgeschlossen werden. Dein bisheriges Konto wurde nicht gelöscht. Öffne Mirsa erneut und starte den Empfang neu.",
                "گواستنەوەی پارێزراو تەواو نەبوو. هەژماری پێشووت نەسڕایەوە. میرسا دووبارە بکەرەوە و وەرگرتن دەست پێ بکەرەوە.",
                "Veguhastina ewle temam nebû. Hesabê te yê berê nehat jêbirin. Mirsa dîsa veke û wergirtinê ji nû dest pê bike."),
            "Open a-Shell and run the same Mirsa command to prepare the transfer, then return and tap Receive session. Do not delete the app.": (
                "Öffne a-Shell und führe denselben Mirsa-Befehl aus, um die Übertragung vorzubereiten. Kehre zurück und tippe auf Sitzung empfangen. Lösche die App nicht.",
                "a-Shell بکەرەوە و هەمان فەرمانی میرسا جێبەجێ بکە بۆ ئامادەکردنی گواستنەوە. پاشان بگەڕێوە و وەرگرتنی دانیشتن هەڵبژێرە. ئەپەکە مەسڕەوە.",
                "a-Shell veke û heman fermana Mirsa bimeşîne da veguhastin amade bibe. Paşê vegere û Danişînê bistîne hilbijêre. Sepanê jê nebe."),
            "The receive request is ready for up to ten minutes. Return to a-Shell to finish sending, then reopen Mirsa to compare the entire security code. The supplied device identity is not yet verified.": (
                "Die Empfangsanfrage ist höchstens zehn Minuten gültig. Schließe das Senden in a-Shell ab und öffne Mirsa erneut, um den gesamten Sicherheitscode zu vergleichen. Die übermittelte Geräteidentität ist noch nicht bestätigt.",
                "داواکاری وەرگرتن بۆ زۆرترین دە خولەک ئامادەیە. بگەڕێوە a-Shell بۆ تەواوکردنی ناردن، پاشان میرسا بکەرەوە بۆ بەراوردکردنی تەواوی کۆدەکە. ناسنامەی ئامێری نێردراو هێشتا پشتڕاست نەکراوەتەوە.",
                "Daxwaza wergirtinê herî zêde deh deqeyan derbasdar e. Ji bo şandinê vegere a-Shell, paşê Mirsa veke û tevahiya kodê berhev bike. Nasnameya cîhazê ya şandî hê nehatiye piştrastkirin."),
            "Compare the entire code with the independent code shown in a-Shell. Approve only if every group matches. This is manual recipient binding, not hardware attestation.": (
                "Vergleiche den gesamten Code mit dem unabhängig in a-Shell angezeigten Code. Bestätige nur, wenn jede Gruppe übereinstimmt. Dies ist eine manuelle Empfängerbindung, kein Hardware-Nachweis.",
                "تەواوی کۆدەکە لەگەڵ کۆدی سەربەخۆی a-Shell بەراورد بکە. تەنها ئەگەر هەموو گرووپەکان یەکسان بن پەسەندی بکە. ئەمە بەستنەوەی دەستیی وەرگرە، نەک بەڵگەی ڕەسەنایەتیی ڕەقەواڵە.",
                "Tevahiya kodê bi koda serbixwe ya di a-Shell de berhev bike. Tenê dema hemû kom hev bin erê bike. Ev girêdana destanî ya wergir e, ne belgeya nasnameya hardware ye."),
            "Session received and account verified. Your password was not transferred.": (
                "Sitzung empfangen und Kontositzung bestätigt. Dein Passwort wurde nicht übertragen.",
                "دانیشتن وەرگیرا و دانیشتنی هەژمارەکە پشتڕاست کرایەوە. وشەی نهێنیت نەگوازرایەوە.",
                "Danişîn hat wergirtin û danişîna hesabê hat piştrastkirin. Şîfreya te nehat veguhastin."),
            "Transfer cancelled. Your current account is unchanged.": (
                "Übertragung abgebrochen. Dein aktuelles Konto ist unverändert.",
                "گواستنەوە هەڵوەشایەوە. هەژماری ئێستات نەگۆڕا.",
                "Veguhastin hat betalkirin. Hesabê te yê niha neguherî.")
        ]
        guard let t = translations[english] else { return tr5(english, arabic, de: english, ckb: arabic, kmr: english) }
        return tr5(english, arabic, de: t.0, ckb: t.1, kmr: t.2)
    }
}
