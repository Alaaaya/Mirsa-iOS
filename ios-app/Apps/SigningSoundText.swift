import Foundation

enum SigningSoundText {
    enum Key: CaseIterable {
        case shareAudio, skipped, loadMore, systemVoice, title, open, policy, original, new, choose, voice, reset, done, empty, unsupported, unsafe, invalid, limits, voiceInfo, text, generate, voiceUnavailable, textLimit, savedPolicy, missingReplacement, editSubtitle, enhanced, premium, previewVoice, downloadVoices, mirsaVoice, onlineOnly, onlineUnavailable, onlineProgress, onlineFailed, cancelVoice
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
        .shareAudio: ["Share audio", "مشاركة الصوت", "Audio teilen", "Deng parve bike", "هاوبەشکردنی دەنگ"],
        .systemVoice: ["iOS voice", "صوت iOS", "iOS-Stimme", "Dengê iOS", "دەنگی iOS"],
        .enhanced: ["Enhanced", "محسّن", "Verbessert", "Pêşketî", "باشکراو"],
        .premium: ["Premium", "ممتاز", "Premium", "Bilind", "نایاب"],
        .previewVoice: ["Preview voice", "اسمع الصوت", "Stimme anhören", "Dengê bibihîze", "گوێ لە دەنگەکە بگرە"],
        .downloadVoices: ["More natural voices can be downloaded in iOS Settings > Accessibility > Spoken Content > Voices.", "فِيك تنزّل أصوات طبيعية أكتر من إعدادات iOS > تسهيلات الاستخدام > المحتوى المنطوق > الأصوات.", "Natürlichere Stimmen kannst du unter iOS Einstellungen > Bedienungshilfen > Gesprochene Inhalte > Stimmen laden.", "Dikare dengên xwezayîtir ji Mîhengên iOS > Gihîştin > Naveroka Axiftî > Deng werin daxistin.", "دەتوانیت دەنگی سروشتیتر لە ڕێکخستنەکانی iOS > دەستڕاگەیشتن > ناوەڕۆکی گوتراو > دەنگەکان دابگریت."],
        .mirsaVoice: ["Mirsa voice", "صوت مرسى", "Mirsa-Stimme", "Dengê Mirsa", "دەنگی Mirsa"],
        .onlineOnly: ["Online only", "بحاجة إنترنت", "Nur online", "Tenê serhêl", "تەنها ئۆنلاین"],
        .onlineUnavailable: ["Mirsa voice needs an internet connection. Try again online or choose an installed voice.", "صوت مرسى بحاجة إنترنت. جرّب لما تتصل أو اختار صوت مثبت.", "Die Mirsa-Stimme benötigt Internet. Versuche es online erneut oder wähle eine installierte Stimme.", "Dengê Mirsa hewcedarê înternetê ye. Dema girêdayî bî dîsa biceribîne an dengeke sazkirî hilbijêre.", "دەنگی Mirsa پێویستی بە ئینتەرنێتە. کاتێک پەیوەست بوویت دووبارە هەوڵ بدەوە یان دەنگێکی دامەزراو هەڵبژێرە."],
        .cancelVoice: ["Cancel generation", "إلغاء التوليد", "Erzeugung abbrechen", "Çêkirinê betal bike", "دروستکردن هەڵبوەشێنەوە"],
        .onlineFailed: ["Mirsa voice could not be generated. Try again or choose an installed voice.", "ما قدرنا نولّد صوت مرسى. جرّب من جديد أو اختار صوت مثبت.", "Die Mirsa-Stimme konnte nicht erzeugt werden. Versuche es erneut oder wähle eine installierte Stimme.", "Dengê Mirsa nehat çêkirin. Dîsa biceribîne an dengeke sazkirî hilbijêre.", "دەنگی Mirsa دروست نەکرا. دووبارە هەوڵ بدەوە یان دەنگێکی دامەزراو هەڵبژێرە."],
        .onlineProgress: ["Generating… up to two minutes", "عم يتولّد… حتى دقيقتين", "Wird erzeugt… bis zu zwei Minuten", "Tê çêkirin… heta du deqeyan", "دروست دەکرێت… تا دوو خولەک"],
        .editSubtitle: ["Name, icon, version, sounds and your own files", "الاسم، الأيقونة، الإصدار، الأصوات وملفاتك الخاصة", "Name, Symbol, Version, Sounds und eigene Dateien", "Nav, îkon, guherto, deng û pelên te", "ناو، ئایکۆن، وەشان، دەنگ و فایلەکانی خۆت"],
        .savedPolicy: ["Saved with this project for every certificate and update. Re-sign to apply.", "محفوظة مع المشروع لكل الشهادات والتحديثات. وقّع من جديد لتطبيقها.", "Für jedes Zertifikat und Update im Projekt gespeichert. Zum Anwenden erneut signieren.", "Ji bo her sertîfîka û nûkirinê di projeyê de tê tomarkirin. Ji bo sepandinê dîsa îmze bike.", "لە پڕۆژەکەدا بۆ هەموو بڕوانامە و نوێکردنەوەیەک پاشەکەوت دەکرێت. بۆ جێبەجێکردن دووبارە واژۆ بکە."],
        .missingReplacement: ["A saved replacement is missing or changed. Select that sound again before signing. The original IPA was kept.", "بديل صوت محفوظ مفقود أو متغيّر. اختاره من جديد قبل التوقيع. ملف IPA الأصلي محفوظ.", "Ein gespeicherter Ersatz fehlt oder wurde verändert. Wähle den Sound vor dem Signieren erneut. Die Original-IPA bleibt erhalten.", "Dengeke nû ya tomarkirî winda ye an guheriye. Berî îmzekirinê wê dîsa hilbijêre. IPA ya orîjînal hatiye parastin.", "دەنگێکی نوێی پاشەکەوتکراو ون بووە یان گۆڕاوە. پێش واژۆکردن دووبارە هەڵیبژێرەوە. IPAی ڕەسەن پارێزراوە."],
        .title: ["App sounds", "أصوات التطبيق", "App-Sounds", "Dengên sepanê", "دەنگەکانی ئەپ"],
        .open: ["Preview or replace sounds (optional)", "معاينة وتبديل الأصوات (اختياري)", "Sounds anhören oder ersetzen (optional)", "Dengan bibihîze an biguherîne (bijartî)", "گوێگرتن یان گۆڕینی دەنگەکان (ئارەزوومەندانە)"],
        .policy: ["Choose a sound and replace it with a file or spoken text", "اختار صوت وبدّلو بملف أو بصوت مكتوب", "Wähle einen Sound und ersetze ihn durch eine Datei oder gesprochenen Text", "Dengek hilbijêre û bi pel an nivîsa dengkirî biguherîne", "دەنگێک هەڵبژێرە و بە فایل یان دەقی خوێندراو بیگۆڕە"],
        .original: ["Original", "الأصلي", "Original", "Orîjînal", "ڕەسەن"],
        .new: ["New", "الجديد", "Neu", "Nû", "نوێ"],
        .choose: ["Audio file", "ملف صوتي", "Audiodatei", "Pela dengî", "فایلی دەنگ"],
        .voice: ["Text to speech", "نص لصوت", "Text vorlesen", "Nivîs bo deng", "دەق بۆ دەنگ"],
        .reset: ["Reset", "استرجاع الأصل", "Zurücksetzen", "Vegeriîne", "گەڕاندنەوە"],
        .done: ["Done", "تم", "Fertig", "Qediya", "تەواو"],
        .empty: ["No supported, readable sound files found.", "ما لقينا ملفات صوت مدعومة وقابلة للقراءة.", "Keine unterstützten lesbaren Audiodateien gefunden.", "Tu pelên dengî yên piştgirîkirî û xwendbar nehatin dîtin.", "هیچ فایلێکی دەنگی پشتگیریکراو و خوێندراوە نەدۆزرایەوە."],
        .unsupported: ["Preview only", "معاينة بس", "Nur anhören", "Tenê bibihîze", "تەنها گوێگرتن"],
        .unsafe: ["This path is not a safe, non-executable app resource.", "هالمسار مو ملف موارد آمن وغير تنفيذي.", "Dieser Pfad ist keine sichere, nicht ausführbare App-Ressource.", "Ev rê çavkaniyeke ewle û nexebitbar a sepanê nîne.", "ئەم ڕێڕەوە سەرچاوەیەکی سەلامەت و ناجێبەجێکار نییە."],
        .invalid: ["This audio cannot be fully decoded or converted safely.", "ما قدرنا نفك أو نحوّل هالصوت بالكامل وبأمان.", "Dieses Audio kann nicht vollständig sicher dekodiert oder konvertiert werden.", "Ev deng bi tevahî û bi ewlehî nayê vekirin an veguhertin.", "ئەم دەنگە بە تەواوی و بە سەلامەتی ناکرێتەوە یان ناگۆڕدرێت."],
        .skipped: ["%@ files were skipped because they could not be read.", "تم تخطي %@ ملف لأنه ما انقرأ.", "%@ Dateien wurden übersprungen, weil sie nicht lesbar waren.", "%@ pelgeh hat derbaskirin ji ber ku nehat xwendin.", "%@ فایل بەزێنرا چونکە نەخوێنرایەوە."],
        .loadMore: ["Load more sounds", "حمّل أصوات أكتر", "Weitere Sounds laden", "Dengên din bar bike", "دەنگی زیاتر باربکە"],
        .limits: ["Audio limit exceeded: 32 MB, 300 seconds, 1 to 2 channels, 8 to 96 kHz; at most 250 replaced sounds and 128 MB of replacements.", "تجاوز حدود الصوت: 32 MB و 300 ثانية وقناة أو قناتين و 8 لحد 96 kHz؛ أقصى شي 250 صوت مبدّل و 128 MB للبدائل.", "Audiolimit überschritten: 32 MB, 300 Sekunden, 1 bis 2 Kanäle, 8 bis 96 kHz; höchstens 250 ersetzte Sounds und 128 MB Ersatzdaten.", "Sînor derbas bû: 32 MB, 300 çirke, 1 heta 2 kanal, 8 heta 96 kHz; herî zêde 250 dengên guhertî û 128 MB dengên nû.", "سنووری دەنگ تێپەڕێندرا، 32 MB و 300 چرکە و 1 تا 2 کەناڵ و 8 تا 96 kHz؛ زۆرترین 250 دەنگی گۆڕدراو و 128 MB بۆ دەنگە نوێکان."],
        .voiceInfo: ["Choose an installed voice for the text language. The best available quality is selected by default. No voice cloning. Up to 500 characters.", "اختار صوت مثبت بلغة النص. أفضل جودة متوفرة بتنختار تلقائياً، بدون استنساخ صوت. لحد 500 حرف.", "Wähle eine installierte Stimme für die Textsprache. Die beste verfügbare Qualität ist vorausgewählt. Kein Stimmenklonen. Bis zu 500 Zeichen.", "Ji bo zimanê nivîsê dengeke sazkirî hilbijêre. Kalîteya herî baş a berdest bixwe tê hilbijartin. Klonkirina dengê tune. Heta 500 tîp.", "دەنگێکی دامەزراو بۆ زمانی دەقەکە هەڵبژێرە. باشترین کوالێتی بەردەست خۆکارانە هەڵدەبژێردرێت. لاساییکردنەوەی دەنگ نییە. تا 500 پیت."],
        .text: ["Text to read", "النص المطلوب", "Vorzulesender Text", "Nivîsa xwendinê", "دەقی خوێندنەوە"],
        .generate: ["Generate preview", "توليد المعاينة", "Vorschau erzeugen", "Pêşdîtinê çêke", "دروستکردنی پێشبینین"],
        .voiceUnavailable: ["No working installed system voice is available for this language. Choose an audio file instead.", "ما في صوت نظام مثبت وشغّال لهاللغة. اختار ملف صوت بدلًا منه.", "Keine funktionierende installierte Systemstimme für diese Sprache verfügbar. Wähle stattdessen eine Audiodatei.", "Ji bo vî zimanî dengê pergalê yê sazkirî û xebitbar tune. Li şûna wê peleke dengî hilbijêre.", "هیچ دەنگێکی کارای دامەزراوی سیستەم بۆ ئەم زمانە نییە. لەبری ئەوە فایلێکی دەنگ هەڵبژێرە."],
        .textLimit: ["Enter between 1 and 500 characters.", "اكتب من حرف لحد 500 حرف.", "Gib 1 bis 500 Zeichen ein.", "Ji 1 heta 500 tîpan binivîse.", "لە 1 تا 500 پیت بنووسە."],
    ]
}
