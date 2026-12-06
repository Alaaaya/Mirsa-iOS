import Foundation

enum SigningSoundText {
    enum Key: CaseIterable {
        case title, open, policy, original, new, choose, voice, reset, done, empty, unsupported, unsafe, invalid, limits, voiceInfo, text, generate, voiceUnavailable, textLimit, savedPolicy, missingReplacement, editSubtitle
    }
    static func text(_ key: Key, language: AppLanguage = AppLanguageStore.snapshot) -> String {
        let column: Int
        switch language {
        case .english: column = 0
        case .arabic: column = 1
        case .german: column = 2
        case .kurmanji: column = 3
        case .sorani: column = 4
        }
        return values[key]![column]
    }
    static let values: [Key: [String]] = [
        .editSubtitle: ["Name, icon, version, sounds and your own files", "الاسم، الأيقونة، الإصدار، الأصوات وملفاتك الخاصة", "Name, Symbol, Version, Sounds und eigene Dateien", "Nav, îkon, guherto, deng û pelên te", "ناو، ئایکۆن، وەشان، دەنگ و فایلەکانی خۆت"],
        .savedPolicy: ["Saved with this project for every certificate and update. Re-sign to apply.", "محفوظة مع المشروع لكل الشهادات والتحديثات. وقّع من جديد لتطبيقها.", "Für jedes Zertifikat und Update im Projekt gespeichert. Zum Anwenden erneut signieren.", "Ji bo her sertîfîka û nûkirinê di projeyê de tê tomarkirin. Ji bo sepandinê dîsa îmze bike.", "لە پڕۆژەکەدا بۆ هەموو بڕوانامە و نوێکردنەوەیەک پاشەکەوت دەکرێت. بۆ جێبەجێکردن دووبارە واژۆ بکە."],
        .missingReplacement: ["A saved replacement is missing or changed. Select that sound again before signing. The original IPA was kept.", "بديل صوت محفوظ مفقود أو متغيّر. اختاره من جديد قبل التوقيع. ملف IPA الأصلي محفوظ.", "Ein gespeicherter Ersatz fehlt oder wurde verändert. Wähle den Sound vor dem Signieren erneut. Die Original-IPA bleibt erhalten.", "Dengeke nû ya tomarkirî winda ye an guheriye. Berî îmzekirinê wê dîsa hilbijêre. IPA ya orîjînal hatiye parastin.", "دەنگێکی نوێی پاشەکەوتکراو ون بووە یان گۆڕاوە. پێش واژۆکردن دووبارە هەڵیبژێرەوە. IPAی ڕەسەن پارێزراوە."],
        .title: ["App sounds", "أصوات التطبيق", "App-Sounds", "Dengên sepanê", "دەنگەکانی ئەپ"],
        .open: ["Preview or replace sounds (optional)", "معاينة وتبديل الأصوات (اختياري)", "Sounds anhören oder ersetzen (optional)", "Dengan bibihîze an biguherîne (bijartî)", "گوێگرتن یان گۆڕینی دەنگەکان (ئارەزوومەندانە)"],
        .policy: ["Original IPA stays unchanged. Replacements keep the original duration, sample rate, channels and PCM encoding. Longer audio is trimmed at the end; shorter audio is padded with silence. Only PCM WAV, CAF and AIFF can be replaced. Preview both versions before signing. Limits per file: 32 MB, 60 seconds, 2 channels, 96 kHz. Up to 250 sounds and 128 MB of replacements.", "ملف IPA الأصلي ما بيتغيّر. البديل بيحتفظ بمدة الأصل وتردد العينة والقنوات وترميز PCM. الطويل بينقص من آخره والقصير بينضافله صمت. التبديل مدعوم بس لـ PCM بصيغ WAV وCAF وAIFF. اسمع النسختين قبل التوقيع. الحد لكل ملف 32 MB و60 ثانية وقناتين و96 kHz، ولحد 250 صوت و128 MB للبدائل.", "Die Original-IPA bleibt unverändert. Ersatz behält Dauer, Abtastrate, Kanäle und PCM-Kodierung. Längere Audios werden am Ende gekürzt, kürzere mit Stille aufgefüllt. Nur PCM in WAV, CAF und AIFF ist ersetzbar. Beide Versionen vor dem Signieren anhören. Pro Datei höchstens 32 MB, 60 Sekunden, 2 Kanäle, 96 kHz. Bis zu 250 Sounds und 128 MB Ersatzdaten.", "IPA ya orîjînal naguherê. Dengê nû dem, rêjeya nimûneyan, kanalan û kodkirina PCM diparêze. Dengê dirêj ji dawiyê tê kurtkirin, yê kurt bi bêdengiyê tê dagirtin. Tenê PCM di WAV, CAF û AIFF de tê guherandin. Berî îmzekirinê her duyan bibihîze. Her pel herî zêde 32 MB, 60 çirke, 2 kanal û 96 kHz. Heta 250 deng û 128 MB dengên nû.", "فایلی IPA ڕەسەن ناگۆڕدرێت. دەنگی نوێ ماوە و ڕێژەی نموونە و کەناڵ و کۆدکردنی PCM دەپارێزێت. درێژەکە لە کۆتایی کورت دەکرێت و کورتەکە بە بێدەنگی پڕ دەکرێتەوە. تەنها PCM لە WAV و CAF و AIFF دەگۆڕدرێت. پێش واژۆکردن گوێ لە هەردووکیان بگرە. بۆ هەر فایل 32 MB و60 چرکە و2 کەناڵ و96 kHz. تا250 دەنگ و128 MB بۆ دەنگە نوێکان."],
        .original: ["Original", "الأصلي", "Original", "Orîjînal", "ڕەسەن"],
        .new: ["New", "الجديد", "Neu", "Nû", "نوێ"],
        .choose: ["Audio file", "ملف صوتي", "Audiodatei", "Pela dengî", "فایلی دەنگ"],
        .voice: ["Text to speech", "نص لصوت", "Text vorlesen", "Nivîs bo deng", "دەق بۆ دەنگ"],
        .reset: ["Reset", "استرجاع الأصل", "Zurücksetzen", "Vegeriîne", "گەڕاندنەوە"],
        .done: ["Done", "تم", "Fertig", "Qediya", "تەواو"],
        .empty: ["No supported, readable sound files found.", "ما لقينا ملفات صوت مدعومة وقابلة للقراءة.", "Keine unterstützten lesbaren Audiodateien gefunden.", "Tu pelên dengî yên piştgirîkirî û xwendbar nehatin dîtin.", "هیچ فایلێکی دەنگی پشتگیریکراو و خوێندراوە نەدۆزرایەوە."],
        .unsupported: ["Preview only. Replacement requires PCM WAV, CAF or AIFF with 16, 24 or 32 bits. The real format must match.", "معاينة بس. التبديل بدو PCM بصيغة WAV أو CAF أو AIFF بدقة 16 أو24 أو32 بت. لازم الصيغة الحقيقية تطابق الأصل.", "Nur Vorschau. Ersatz erfordert PCM in WAV, CAF oder AIFF mit 16, 24 oder 32 Bit. Das echte Format muss übereinstimmen.", "Tenê pêşdîtin. Guherandin PCM WAV, CAF an AIFF bi 16, 24 an 32 bit dixwaze. Formata rast divê li hev were.", "تەنها پێشبینین. گۆڕین پێویستی بە PCM لە WAV یان CAF یان AIFF بە16 یان24 یان32 بیت هەیە. فۆرماتی ڕاستەقینە دەبێت یەکسان بێت."],
        .unsafe: ["This path is not a safe, non-executable app resource.", "هالمسار مو ملف موارد آمن وغير تنفيذي.", "Dieser Pfad ist keine sichere, nicht ausführbare App-Ressource.", "Ev rê çavkaniyeke ewle û nexebitbar a sepanê nîne.", "ئەم ڕێڕەوە سەرچاوەیەکی سەلامەت و ناجێبەجێکار نییە."],
        .invalid: ["This audio cannot be fully decoded or converted safely.", "ما قدرنا نفك أو نحوّل هالصوت بالكامل وبأمان.", "Dieses Audio kann nicht vollständig sicher dekodiert oder konvertiert werden.", "Ev deng bi tevahî û bi ewlehî nayê vekirin an veguhertin.", "ئەم دەنگە بە تەواوی و بە سەلامەتی ناکرێتەوە یان ناگۆڕدرێت."],
        .limits: ["Audio limit exceeded: 32 MB, 60 seconds, 1 bis 2 channels, 8 bis 96 kHz; at most 250 sounds, 128 MB of replacements and 50,000 resource paths.", "تجاوز حدود الصوت، 32 MB و60 ثانية وقناة أو قناتين و8 لحد96 kHz؛ أقصى شي250 صوت و128 MB للبدائل و50000 مسار موارد.", "Audiolimit überschritten: 32 MB, 60 Sekunden, 1 bis 2 Kanäle, 8 bis 96 kHz; höchstens 250 Sounds, 128 MB Ersatzdaten und 50.000 Ressourcenpfade.", "Sînor derbas bû: 32 MB, 60 çirke, 1 heta 2 kanal, 8 heta 96 kHz; herî zêde 250 deng, 128 MB dengên nû û 50.000 rê.", "سنووری دەنگ تێپەڕێندرا، 32 MB و60 چرکە و1 تا2 کەناڵ و8 تا96 kHz؛ زۆرترین250 دەنگ و128 MB بۆ دەنگە نوێکان و50000 ڕێڕەو."],
        .voiceInfo: ["Uses an available system voice in your app language. No voice cloning or paid service. Up to 500 characters. Some languages have no installed voice.", "بيستخدم صوت نظام متوفر بلغة التطبيق، بدون استنساخ صوت أو خدمة مدفوعة. لحد500 حرف. بعض اللغات ما إلها صوت مثبت.", "Verwendet eine verfügbare Systemstimme in deiner App-Sprache. Kein Stimmenklonen, kein Bezahldienst. Bis zu 500 Zeichen. Nicht jede Sprache hat eine installierte Stimme.", "Dengê pergalê yê berdest bi zimanê sepanê bi kar tîne. Ne klonkirina dengê ye ne xizmeteke bi pere ye. Heta 500 tîp. Hin ziman dengê sazkirî nînin.", "دەنگی بەردەستی سیستەم بە زمانی ئەپ بەکاردێنێت. نە لاساییکردنەوەی دەنگ و نە خزمەتگوزاری پارەدارە. تا500 پیت. هەندێک زمان دەنگی دامەزراویان نییە."],
        .text: ["Text to read", "النص المطلوب", "Vorzulesender Text", "Nivîsa xwendinê", "دەقی خوێندنەوە"],
        .generate: ["Generate preview", "توليد المعاينة", "Vorschau erzeugen", "Pêşdîtinê çêke", "دروستکردنی پێشبینین"],
        .voiceUnavailable: ["No working installed system voice is available for this language. Choose an audio file instead.", "ما في صوت نظام مثبت وشغّال لهاللغة. اختار ملف صوت بدلًا منه.", "Keine funktionierende installierte Systemstimme für diese Sprache verfügbar. Wähle stattdessen eine Audiodatei.", "Ji bo vî zimanî dengê pergalê yê sazkirî û xebitbar tune. Li şûna wê peleke dengî hilbijêre.", "هیچ دەنگێکی کارای دامەزراوی سیستەم بۆ ئەم زمانە نییە. لەبری ئەوە فایلێکی دەنگ هەڵبژێرە."],
        .textLimit: ["Enter between 1 and 500 characters.", "اكتب من حرف لحد500 حرف.", "Gib 1 bis 500 Zeichen ein.", "Ji 1 heta 500 tîpan binivîse.", "لە1 تا500 پیت بنووسە."],
    ]
}
