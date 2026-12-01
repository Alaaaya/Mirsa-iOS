import Foundation

extension MirsaTr {
    /// Legacy (pairing, wallet, passcode, wallpaper) screen literals: English key -> (ar, ckb, kmr).
    static func lit(_ en: String) -> String {
        guard let t = legacy[en] else { return german(en) }
        switch AppLanguageStore.shared.current {
        case .english: return en
        case .german: return deByEnglish[en] ?? en
        case .arabic: return t.0
        case .sorani: return t.1
        case .kurmanji: return t.2
        }
    }

    static let legacy: [String: (String, String, String)] = [
        "Couldn't delete crash logs. Enable LocalDevVPN and check pairing, then try again.": ("ما قدرت احذف سجلات الكراش. شغّل LocalDevVPN وتأكد من الاقتران وجرّب كمان مرة.", "نەتوانرا تۆمارەکانی تێکچوون بسڕدرێنەوە. LocalDevVPN چالاک بکە و هاوتاکردن بپشکنە، پاشان دووبارە هەوڵ بدە.", "Tomarên ketinê nehatin jêbirin. LocalDevVPN çalak bike û cotkirinê kontrol bike, paşê dîsa biceribîne."),
        "Delete all crash logs?": ("متأكد بدك تحذف كل السجلات؟", "دڵنیایت دەتەوێت هەموو تۆمارەکانی تێکچوون بسڕیتەوە؟", "Tu dixwazî hemû tomarên ketinê jê bibî?"),
        "Delete all": ("حذف الكل", "سڕینەوەی هەمووی", "Hemûyan jê bibe"),
        // #26: signing crash record (Kurdish falls back to English here).
        "Signing was interrupted": ("التوقيع انقطع فجأة", "Signing was interrupted", "Signing was interrupted"),
        "Memory": ("الذاكرة", "Memory", "Memory"),
        "Free memory": ("الذاكرة الحرة", "Free memory", "Free memory"),
        "Signing": ("التوقيع", "Signing", "Signing"),
        "Packaging": ("التغليف", "Packaging", "Packaging"),
        "Installing": ("التثبيت", "Installing", "Installing"),
        "App": ("التطبيق", "App", "App"),
        "Step": ("الخطوة", "Step", "Step"),
        "Started": ("بدأ", "Started", "Started"),
        "Signed IPA": ("الـ IPA الموقّع", "IPA واژۆکراو", "IPA îmzekirî"),
        "Exported IPA": ("الـ IPA المصدّر", "IPA هەناردەکراو", "IPA derxistî"),
        "Staged changes": ("التعديلات المجهّزة", "گۆڕانکارییە ئامادەکراوەکان", "Guhertinên amadekirî"),
        "Extracted app": ("ملفات التطبيق المستخرجة", "فایلە دەرهێنراوەکانی ئەپ", "Pelên sepanê yên derxistî"),
        "Project icon": ("أيقونة المشروع", "ئایکۆنی پڕۆژە", "Îkona projeyê"),
        "Project configuration": ("إعدادات المشروع", "ڕێکخستنەکانی پڕۆژە", "Mîhengên projeyê"),
        "Original IPA": ("الـ IPA الأصلي", "IPA ئەسڵی", "IPA orîjînal"),
        "No logs yet. Import a .ips crash report using the import button. Mirsa cannot read other apps’ system logs.": ("ما في سجلات بعد. استورد تقرير أعطال .ips من زر الاستيراد. ميرسا ما بيقدر يقرأ سجلات النظام لتطبيقات ثانية.", "هێشتا تۆمار نییە. ڕاپۆرتی .ips هاوردە بکە. Mirsa ناتوانێت تۆماری سیستەمی ئەپەکانی تر بخوێنێتەوە.", "Hê tomar tune. Rapora .ips bişîne hundir. Mirsa nikare tomarên pergalê yên sepanên din bixwîne."),
        "Existing project files from their actual storage locations.": ("ملفات المشروع الموجودة بمكان تخزينها الفعلي.", "فایلە هەبووەکانی پڕۆژە لە شوێنی ڕاستەقینەی پاشەکەوتکردنیان.", "Pelên heyî yên projeyê ji cihên rastîn ên tomarkirinê."),
        "Date": ("تاريخ", "بەروار", "Dîrok"),
        "Data": ("بيانات", "داتا", "Dane"),
        "Dict": ("قاموس", "فەرهەنگ", "Ferheng"),
        "Dictionary": ("قاموس", "فەرهەنگ", "Ferheng"),
        "Array": ("مصفوفة", "ڕیز", "Rêz"),
        "Bool": ("منطقي", "لۆژیکی", "Mantiqî"),
        "Real": ("عدد عشري", "ژمارەی دەهەمی", "Hejmara dehî"),
        "Integer": ("عدد صحيح", "ژمارەی تەواو", "Hejmara tam"),
        "String": ("نص", "دەق", "Nivîs"),
        "Add value": ("إضافة قيمة", "زیادکردنی بەها", "Nirxekê zêde bike"),
        "Value": ("القيمة", "بەها", "Nirx"),
        "Type": ("النوع", "جۆر", "Cure"),
        "Key": ("المفتاح", "کلیل", "Kilît"),
        "Root": ("الجذر", "ڕەگ", "Kok"),
        "Search keys and values": ("ابحث بالمفاتيح والقيم", "گەڕان لە کلیل و بەهاکان", "Di kilît û nirxan de bigere"),
        "Changes are staged. Sign the app again before installing.": ("التعديلات بتنحفظ للمشروع. وقّع التطبيق من جديد قبل تثبيته.", "گۆڕانکارییەکان بۆ پڕۆژەکە پاشەکەوت دەکرێن. پێش دامەزراندن دووبارە واژۆی بکە.", "Guhertin ji bo projeyê tên tomarkirin. Berî sazkirinê sepanê dîsa îmze bike."),
        "Raw XML": ("XML خام", "XML خاو", "XML xav"),
        "Tree": ("الشجرة", "دارەکە", "Dar"),
        "Edit": ("تعديل", "دەستکاری", "Biguherîne"),
        "Staged (applied at signing)": ("مُجهّز (يُطبَّق عند التوقيع)", "ئامادەکراو (لە کاتی واژۆکردن جێبەجێ دەکرێت)", "Amadekirî (di dema îmzekirinê de tê sepandin)"),
        "Undo": ("تراجع", "پاشگەزبوونەوە", "Vegerîne"),
        "Files": ("الملفات", "فایلەکان", "Pel"),
        "Folders": ("المجلدات", "بوخچەکان", "Peldank"),
        "App bundle": ("محتوى التطبيق", "ناوەڕۆکی ئەپ", "Naveroka sepanê"),
        "Signed": ("موقّع", "واژۆکراو", "Îmzekirî"),
        "Not signed": ("غير موقّع", "واژۆ نەکراو", "Nehatiye îmzekirin"),
        "Binary plist (saved as binary, shown as XML)": ("Plist ثنائية (تُحفظ ثنائية وتُعرض كـ XML)", "Plistی باینەری (بە باینەری پاشەکەوت دەکرێت، وەک XML پیشان دەدرێت)", "Plist-a binary (wek binary tê tomarkirin, wek XML tê nîşandan)"),
        "XML plist": ("Plist بصيغة XML", "Plistی XML", "Plist-a XML"),
        "Delete?": ("حذف؟", "بسڕدرێتەوە؟", "Jê bibe?"),
        "Delete when signing": ("احذف عند التوقيع", "لە کاتی واژۆکردن بسڕەوە", "Di dema îmzekirinê de jê bibe"),
        "The original bundle is not changed. This is only applied to the signing copy.": ("الحزمة الأصلية لا تتغيّر. يُطبَّق هذا على نسخة التوقيع فقط.", "بەندڵی ئەسڵی ناگۆڕێت. ئەمە تەنها بەسەر کۆپییەکەی واژۆکردندا جێبەجێ دەکرێت.", "Bundle-a orîjînal nayê guhertin. Ev tenê li ser kopiya îmzekirinê tê sepandin."),
        "Rename": ("إعادة تسمية", "گۆڕینی ناو", "Navê biguherîne"),
        "Name": ("الاسم", "ناو", "Nav"),
        "Delete": ("حذف", "سڕینەوە", "Jê bibe"),
        "Protected": ("محمي", "پارێزراو", "Parastî"),
        "Stage": ("تجهيز", "ئامادەکردن", "Amade bike"),
        "Staged with warnings": ("جُهّز مع تحذيرات", "بە ئاگادارییەوە ئامادەکرا", "Bi hişyariyê hat amadekirin"),
        "OK": ("حسناً", "باشە", "Baş e"),
        "Not editable.": ("غير قابل للتعديل.", "ناتوانرێت دەستکاری بکرێت.", "Nayê guherandin."),
        "Donate & Support": ("دعم المطوّر", "پشتگیری و دەستخۆشی", "Piştgirî û Bexş"),
        "Donate with PayPal": ("التبرع عبر PayPal", "بەخشین بە PayPal", "Bi PayPal bexş bike"),
        "Recipient: Maksym Reva": ("المستلم: Maksym Reva", "وەرگر: Maksym Reva", "Wergir: Maksym Reva"),
        "Thank you so much for supporting Mirsa development! ❤️": ("شكراً جزيلاً لدعمك تطوير Mirsa! ❤️", "زۆر سوپاس بۆ پشتگیریکردنت لە گەشەپێدانی Mirsa! ❤️", "Gelek spas ji bo piştgiriya te ji pêşketina Mirsa re! ❤️"),
        "Welcome to Mirsa!": ("أهلاً بك في Mirsa!", "بەخێربێیت بۆ Mirsa!", "Bi xêr hatî Mirsa!"),
        "Free & Open Source • Developed by @mak5er": ("مجاني ومفتوح المصدر • طوّره @mak5er", "بێبەرامبەر و سەرچاوە کراوە • گەشەی پێداوە @mak5er", "Belaş û çavkaniya vekirî • Pêşxistî ji aliyê @mak5er"),
        "Continue to Mirsa": ("المتابعة إلى Mirsa", "بەردەوامبە بۆ Mirsa", "Biçe Mirsa"),
        "Don't show this popup on startup": ("لا تُظهر هذه النافذة عند التشغيل", "ئەم پەنجەرەیە لە دەستپێکردندا پیشان مەدە", "Vê pencereyê di destpêkê de nîşan nede"),
        "You can reopen donation options anytime in Credits › Donate ❤️": ("يمكنك إعادة فتح خيارات التبرع في أي وقت من الاعتمادات › التبرع ❤️", "دەتوانیت هەر کاتێک بژاردەکانی بەخشین لە Credits › Donate بکەیتەوە ❤️", "Tu dikarî her dem vebijarkên bexşê ji Credits › Donate veke ❤️"),
        "Support Creator": ("دعم المطوّر", "پشتگیری لە دروستکەر", "Piştgiriya Afirîner"),
        "Close": ("إغلاق", "داخستن", "Bigire"),
        "Done": ("تم", "تەواو", "Qediya"),
        "Where to find your pairing file": ("أين تجد ملف الاقتران", "فایلی جووتکردن لە کوێ بدۆزیتەوە", "Pelê cotkirinê li ku bibînî"),
        "Mirsa can import pairing files exported by SideStore, LiveContainer, iLoader, or your computer.": ("يستطيع Mirsa استيراد ملفات الاقتران المصدّرة من SideStore أو LiveContainer أو iLoader أو من حاسوبك.", "Mirsa دەتوانێت فایلەکانی جووتکردن هاوردە بکات کە لە SideStore، LiveContainer، iLoader یان کۆمپیوتەرەکەتەوە دەرهێنراون.", "Mirsa dikare pelên cotkirinê yên ji SideStore, LiveContainer, iLoader an komputera te têne derxistin têxe."),
        "Recommended": ("موصى به", "پێشنیارکراو", "Pêşniyarkirî"),
        "SideStore automatically creates a pairing file during setup. You can pick it directly in the Files app:": ("ينشئ SideStore ملف اقتران تلقائياً أثناء الإعداد. يمكنك اختياره مباشرة من تطبيق الملفات:", "SideStore لە کاتی ڕێکخستندا خۆکارانە فایلی جووتکردن دروست دەکات. دەتوانیت ڕاستەوخۆ لە ئەپی Files هەڵیبژێریت:", "SideStore di dema sazkirinê de bixweber pelê cotkirinê çêdike. Tu dikarî rasterast ji sepana Files hilbijêrî:"),
        "Path in Files app:": ("المسار في تطبيق الملفات:", "ڕێڕەو لە ئەپی Files:", "Rêya di sepana Files de:"),
        "On My iPhone › SideStore › ALTPairingFile.mobiledevicepairing": ("على iPhone › SideStore › ALTPairingFile.mobiledevicepairing", "لەسەر iPhone › SideStore › ALTPairingFile.mobiledevicepairing", "Li ser iPhone › SideStore › ALTPairingFile.mobiledevicepairing"),
        "LiveContainer (SideStore inside)": ("LiveContainer (مع SideStore بداخله)", "LiveContainer (SideStore لەناوییەتی)", "LiveContainer (SideStore tê de)"),
        "If you run SideStore inside LiveContainer, the pairing file is stored inside LiveContainer's app storage:": ("إذا شغّلت SideStore داخل LiveContainer فملف الاقتران مخزّن داخل مساحة LiveContainer:", "ئەگەر SideStore لەناو LiveContainer کار بکەیت، فایلی جووتکردن لەناو بەرگەی LiveContainer هەڵدەگیرێت:", "Heke SideStore di nav LiveContainer de bixebitînî, pelê cotkirinê di nav depoya LiveContainer de tê tomarkirin:"),
        "On My iPhone › LiveContainer › SideStore › Documents › ALTPairingFile.mobiledevicepairing": ("على iPhone › LiveContainer › SideStore › Documents › ALTPairingFile.mobiledevicepairing", "لەسەر iPhone › LiveContainer › SideStore › Documents › ALTPairingFile.mobiledevicepairing", "Li ser iPhone › LiveContainer › SideStore › Documents › ALTPairingFile.mobiledevicepairing"),
        "• In iLoader: Settings › Export Pairing File › save to Files.\n• In Jitterbug: Export your <UDID>.mobiledevicepairing.\n• On PC/Mac: Run jitterbugpair or export from SideServer / AltServer, then AirDrop to your iPhone.": ("• في iLoader: الإعدادات › تصدير ملف الاقتران › احفظه في الملفات.\n• في Jitterbug: صدّر <UDID>.mobiledevicepairing.\n• على PC/Mac: شغّل jitterbugpair أو صدّر من SideServer / AltServer ثم أرسله بـ AirDrop إلى iPhone.", "• لە iLoader: Settings › Export Pairing File › لە Files هەڵیبگرە.\n• لە Jitterbug: <UDID>.mobiledevicepairing دەربهێنە.\n• لەسەر PC/Mac: jitterbugpair کار پێبکە یان لە SideServer / AltServer دەری بهێنە، پاشان بە AirDrop بینێرە بۆ iPhone.", "• Di iLoader de: Settings › Export Pairing File › di Files de tomar bike.\n• Di Jitterbug de: <UDID>.mobiledevicepairing derxe.\n• Li ser PC/Mac: jitterbugpair bixebitîne an ji SideServer / AltServer derxe, paşê bi AirDrop bişîne iPhone."),
        "Manual Drop in Files App": ("إسقاط يدوي في تطبيق الملفات", "فڕێدانی دەستی لە ئەپی Files", "Avêtina destî di sepana Files de"),
        "You can also copy any .mobiledevicepairing or .plist file directly into:": ("يمكنك أيضاً نسخ أي ملف .mobiledevicepairing أو .plist مباشرة إلى:", "هەروەها دەتوانیت هەر فایلێکی .mobiledevicepairing یان .plist ڕاستەوخۆ کۆپی بکەیت بۆ:", "Tu her wiha dikarî her pelê .mobiledevicepairing an .plist rasterast kopî bikî ber bi:"),
        "Files app › On My iPhone › Mirsa": ("تطبيق الملفات › على iPhone › Mirsa", "ئەپی Files › لەسەر iPhone › Mirsa", "Sepana Files › Li ser iPhone › Mirsa"),
        "It will immediately appear under 'Discovered in Documents' in Mirsa.": ("سيظهر فوراً ضمن «المكتشف في المستندات» في Mirsa.", "یەکسەر لە «Discovered in Documents» لە Mirsa دا دەردەکەوێت.", "Wê tavilê di bin «Discovered in Documents» de di Mirsa de xuya bibe."),
        "Import Pairing File Now": ("استيراد ملف الاقتران الآن", "ئێستا فایلی جووتکردن هاوردە بکە", "Niha pelê cotkirinê têxe"),
        "Pairing Guide": ("دليل الاقتران", "ڕێبەری جووتکردن", "Rêbera Cotkirinê"),
        "Notice": ("تنبيه", "ئاگاداری", "Hişyarî"),
        "Success! 🎉": ("تمّ بنجاح! 🎉", "سەرکەوتوو بوو! 🎉", "Serkeftî! 🎉"),
        "Apply custom wallet card skins and passcode themes on-device. Supports iOS 18.0 – 27.2 beta 2 (iOS 27.2 beta 3+ patched).": ("طبّق أشكال بطاقات المحفظة وثيمات رمز القفل على الجهاز. يدعم iOS 18.0 – 27.2 beta 2 (iOS 27.2 beta 3 وما بعده مُرقَّع).", "شێوەی کارتی جزدان و ڕووکاری کۆدی قوفڵ لەسەر ئامێرەکە جێبەجێ بکە. iOS 18.0 – 27.2 beta 2 پشتگیری دەکات (iOS 27.2 beta 3 و دواتر چاککراوە).", "Çermên kartên Wallet û temayên koda kilîtê li ser cihazê bisepîne. iOS 18.0 – 27.2 beta 2 piştgirî dike (iOS 27.2 beta 3 û nûtir hatiye çareserkirin)."),
        "iOS 27.2 beta 3 or newer detected: Apple patched the AirTraffic exploit on this version. Operations will likely fail.": ("تم اكتشاف iOS 27.2 beta 3 أو أحدث: رقعت Apple ثغرة AirTraffic في هذا الإصدار. ستفشل العمليات غالباً.", "iOS 27.2 beta 3 یان نوێتر دۆزرایەوە: Apple کەلێنی AirTrafficی لەم وەشانەدا چاک کردووە. زۆرجار کارەکان شکست دەهێنن.", "iOS 27.2 beta 3 an nûtir hat dîtin: Apple di vê guhertoyê de qulika AirTraffic çareser kiriye. Dibe ku operasyon têk biçin."),
        "Network": ("الشبكة", "تۆڕ", "Tor"),
        "Active Pairing": ("الاقتران النشط", "جووتکردنی چالاک", "Cotkirina çalak"),
        "Ready to exploit ✅": ("جاهز للتنفيذ ✅", "ئامادەیە ✅", "Amade ye ✅"),
        "Not Paired": ("غير مقترن", "جووت نەکراوە", "Nehatiye cotkirin"),
        "Delete Pairing File": ("حذف ملف الاقتران", "سڕینەوەی فایلی جووتکردن", "Pelê cotkirinê jê bibe"),
        "Delete Pairing": ("حذف الاقتران", "سڕینەوەی جووتکردن", "Cotkirinê jê bibe"),
        "Cancel": ("إلغاء", "هەڵوەشاندنەوە", "Betal bike"),
        "The active pairing credentials will be removed so you can re-pair or import another file.": ("ستُزال بيانات الاقتران الحالية لتتمكن من إعادة الاقتران أو استيراد ملف آخر.", "زانیارییەکانی جووتکردنی ئێستا لادەبرێن تا بتوانیت دووبارە جووت بکەیتەوە یان فایلێکی تر هاوردە بکەیت.", "Agahiyên cotkirinê yên heyî têne rakirin da ku tu dîsa cot bikî an pelekî din têxî."),
        "Pairing File": ("ملف الاقتران", "فایلی جووتکردن", "Pelê cotkirinê"),
        "Import Pairing File…": ("استيراد ملف الاقتران…", "هاوردەکردنی فایلی جووتکردن…", "Pelê cotkirinê têxe…"),
        "Where to find SideStore / LiveContainer pairing file?": ("أين أجد ملف اقتران SideStore / LiveContainer؟", "فایلی جووتکردنی SideStore / LiveContainer لە کوێ دەدۆزمەوە؟", "Pelê cotkirinê yê SideStore / LiveContainer li ku bibînim?"),
        "Supports .mobiledevicepairing, .plist, or .mobilepair exported from SideStore, iLoader, AltStore, Jitterbug, or Mac/PC.": ("يدعم .mobiledevicepairing و .plist و .mobilepair المصدّرة من SideStore أو iLoader أو AltStore أو Jitterbug أو Mac/PC.", "پشتگیری .mobiledevicepairing، .plist و .mobilepair دەکات کە لە SideStore، iLoader، AltStore، Jitterbug یان Mac/PC دەرهێنراون.", "Piştgirî dide .mobiledevicepairing, .plist û .mobilepair yên ji SideStore, iLoader, AltStore, Jitterbug an Mac/PC."),
        "Discovered in Documents:": ("المكتشف في المستندات:", "دۆزراوەتەوە لە بەڵگەنامەکان:", "Di belgeyan de hat dîtin:"),
        "Use": ("استخدام", "بەکارهێنان", "Bi kar bîne"),
        "Pair on This iPhone": ("اقتران على هذا iPhone", "جووتکردن لەسەر ئەم iPhone", "Li ser vê iPhone cot bike"),
        "ENTER THIS PIN ON THIS IPHONE:": ("أدخل هذا الرمز على هذا iPhone:", "ئەم کۆدە لەسەر ئەم iPhone بنووسە:", "Vê kodê li ser vê iPhone binivîse:"),
        "Copy": ("نسخ", "کۆپی", "Kopî bike"),
        "Settings › Privacy & Security › Developer Mode › Pair with Mirsa": ("الإعدادات › الخصوصية والأمان › وضع المطوّر › اقتران مع Mirsa", "Settings › Privacy & Security › Developer Mode › Pair with Mirsa", "Settings › Privacy & Security › Developer Mode › Pair with Mirsa"),
        "Open Settings App Now": ("فتح تطبيق الإعدادات الآن", "ئێستا ئەپی Settings بکەرەوە", "Niha sepana Settings veke"),
        "Cancel Pairing": ("إلغاء الاقتران", "هەڵوەشاندنەوەی جووتکردن", "Cotkirinê betal bike"),
        "Setup LocalDevVPN:": ("إعداد LocalDevVPN:", "ڕێکخستنی LocalDevVPN:", "Sazkirina LocalDevVPN:"),
        "Device IP:": ("IP الجهاز:", "IPی ئامێر:", "IP-ya cihazê:"),
        "Assign Card Skin": ("تعيين شكل البطاقة", "دانانی شێوەی کارت", "Çermê kartê destnîşan bike"),
        "Tap to choose photo": ("اضغط لاختيار صورة", "دەستی پێوە بنێ بۆ هەڵبژاردنی وێنە", "Bikirtîne da ku wêneyekî hilbijêrî"),
        "Rename Card": ("إعادة تسمية البطاقة", "گۆڕینی ناوی کارت", "Navê kartê biguherîne"),
        "Card Name (e.g. Monobank)": ("اسم البطاقة (مثل Monobank)", "ناوی کارت (بۆ نموونە Monobank)", "Navê kartê (mînak Monobank)"),
        "Save": ("حفظ", "هەڵگرتن", "Tomar bike"),
        "Enter a custom display name or bank name for this card.": ("أدخل اسماً مخصصاً أو اسم البنك لهذه البطاقة.", "ناوێکی تایبەت یان ناوی بانک بۆ ئەم کارتە بنووسە.", "Ji bo vê kartê navekî taybet an navê bankê binivîse."),
        "Add Card Manually": ("إضافة بطاقة يدوياً", "زیادکردنی کارت بە دەستی", "Kartê bi destî zêde bike"),
        "Set Skin for All Cards...": ("تعيين الشكل لكل البطاقات...", "دانانی شێوە بۆ هەموو کارتەکان...", "Çerm ji bo hemû kartan destnîşan bike..."),
        "Select All": ("تحديد الكل", "هەموو هەڵبژێرە", "Hemûyan hilbijêre"),
        "Deselect All": ("إلغاء تحديد الكل", "هەموو لابەرە لە هەڵبژاردن", "Hemû ji hilbijartinê derxe"),
        "Clear All Cards": ("مسح كل البطاقات", "پاککردنەوەی هەموو کارتەکان", "Hemû kartan paqij bike"),
        "Photo Library": ("مكتبة الصور", "کتێبخانەی وێنە", "Pirtûkxaneya Wêneyan"),
        "Choose from Files…": ("اختيار من الملفات…", "هەڵبژاردن لە Files…", "Ji Files hilbijêre…"),
        "Couldn't Load Photo": ("تعذّر تحميل الصورة", "نەتوانرا وێنەکە بار بکرێت", "Wêne nehat barkirin"),
        "Choose another image or try downloading the photo to your iPhone first.": ("اختر صورة أخرى أو جرّب تنزيل الصورة إلى iPhone أولاً.", "وێنەیەکی تر هەڵبژێرە یان سەرەتا وێنەکە دابگرە بۆ iPhone.", "Wêneyekî din hilbijêre an pêşî wêne daxe ser iPhone."),
        "Live Scanner Active": ("الماسح المباشر نشط", "سکانەری ڕاستەوخۆ چالاکە", "Skanera zindî çalak e"),
        "Scanner Status": ("حالة الماسح", "دۆخی سکانەر", "Rewşa skanerê"),
        "Stop": ("إيقاف", "وەستاندن", "Raweste"),
        "Flashing…": ("جارٍ التنفيذ…", "دەنووسرێت…", "Tê sepandin…"),
        "Retry": ("إعادة المحاولة", "دووبارە هەوڵبدەرەوە", "Dîsa biceribîne"),
        "Flash": ("تنفيذ", "جێبەجێکردن", "Bisepîne"),
        "No Cards Detected Yet": ("لم يتم اكتشاف بطاقات بعد", "هێشتا هیچ کارتێک نەدۆزراوەتەوە", "Hê tu kart nehatine dîtin"),
        "Tap **Scan Cards** in the toolbar above.": ("اضغط **Scan Cards** في شريط الأدوات أعلاه.", "**Scan Cards** لە شریتی ئامرازەکانی سەرەوە دابگرە.", "**Scan Cards** di darika amûran a jorîn de bikirtîne."),
        "On this iPhone, **double-click the Side button** (Apple Pay), authenticate with **Face ID**, and **tap your card**.": ("على هذا iPhone، **اضغط مرتين على الزر الجانبي** (Apple Pay)، وثّق بـ **Face ID**، ثم **المس بطاقتك**.", "لەسەر ئەم iPhone، **دوو جار دوگمەی لا دابگرە** (Apple Pay)، بە **Face ID** پشتڕاستی بکەرەوە، پاشان **کارتەکەت بپەستێنە**.", "Li ser vê iPhone, **du caran bişkojka aliyê bikirtîne** (Apple Pay), bi **Face ID** piştrast bike, paşê **kartê xwe bikirtîne**."),
        "Your card will appear here automatically!": ("ستظهر بطاقتك هنا تلقائياً!", "کارتەکەت خۆکارانە لێرە دەردەکەوێت!", "Karta te wê bixweber li vir xuya bibe!"),
        "Add Manually": ("إضافة يدوية", "زیادکردنی دەستی", "Bi destî zêde bike"),
        "Card Hash": ("هاش البطاقة", "هاشی کارت", "Hash-a kartê"),
        "Paste card hash (e.g. M6nDwZrkYbFl…)": ("الصق هاش البطاقة (مثل M6nDwZrkYbFl…)", "هاشی کارت بلکێنە (بۆ نموونە M6nDwZrkYbFl…)", "Hash-a kartê bi cih bike (mînak M6nDwZrkYbFl…)"),
        "You can add multiple hashes at once — separate them with spaces, commas, or newlines.": ("يمكنك إضافة عدة هاشات دفعة واحدة، افصل بينها بمسافات أو فواصل أو أسطر جديدة.", "دەتوانیت چەند هاشێک بە یەکجار زیاد بکەیت، بە بۆشایی، کۆما یان دێڕی نوێ جیایان بکەرەوە.", "Tu dikarî çend hash bi carekê zêde bikî, bi valahî, vîrgul an rêzên nû ji hev veqetîne."),
        "Add Card": ("إضافة بطاقة", "زیادکردنی کارت", "Kartê zêde bike"),
        "Add": ("إضافة", "زیادکردن", "Zêde bike"),
        "Passcode Theme": ("ثيم رمز القفل", "ڕووکاری کۆدی قوفڵ", "Mijara koda kilîtê"),
        "Themes in App Folder (On My iPhone › Mirsa)": ("الثيمات في مجلد التطبيق (على iPhone › Mirsa)", "ڕووکارەکان لە بوخچەی ئەپ (لەسەر iPhone › Mirsa)", "Mijar di peldanka sepanê de (Li ser iPhone › Mirsa)"),
        "Load": ("تحميل", "بارکردن", "Bar bike"),
        "Browse Files": ("تصفّح الملفات", "گەڕان لە فایلەکان", "Li pelan bigere"),
        "Clear": ("مسح", "پاککردنەوە", "Paqij bike"),
        "Interactive Lock Screen Preview": ("معاينة تفاعلية لشاشة القفل", "پێشبینینی کارلێککەری شاشەی قوفڵ", "Pêşdîtina înteraktîf a ekrana kilîtê"),
        "Theme Information": ("معلومات الثيم", "زانیاری ڕووکار", "Agahiya mijarê"),
        "Edit in Theme Creator": ("تعديل في Theme Creator", "دەستکاری لە Theme Creator", "Di Theme Creator de biguherîne"),
        "Remove / Unload Theme": ("إزالة / إلغاء تحميل الثيم", "لابردن / داگرتنی ڕووکار", "Mijarê rake / bar neke"),
        "Flashing Theme…": ("جارٍ تنفيذ الثيم…", "ڕووکار دەنووسرێت…", "Mijar tê sepandin…"),
        "Retry Flash Theme": ("إعادة محاولة تنفيذ الثيم", "دووبارە هەوڵی نووسینی ڕووکار", "Sepandina mijarê dîsa biceribîne"),
        "Flash Theme to iPhone": ("تنفيذ الثيم على iPhone", "نووسینی ڕووکار بۆ iPhone", "Mijarê li iPhone bisepîne"),
        "Flash & Language Target": ("هدف التنفيذ واللغة", "ئامانجی نووسین و زمان", "Armanca sepandinê û ziman"),
        "System Caches": ("ذاكرة النظام المؤقتة", "کاشی سیستەم", "Kaşên pergalê"),
        "TelephonyUI-10 (iOS 18+)": ("TelephonyUI-10 (iOS 18+)", "TelephonyUI-10 (iOS 18+)", "TelephonyUI-10 (iOS 18+)"),
        "TelephonyUI-9 (iOS 16–17)": ("TelephonyUI-9 (iOS 16–17)", "TelephonyUI-9 (iOS 16–17)", "TelephonyUI-9 (iOS 16–17)"),
        "TelephonyUI-8 (iOS 14–15)": ("TelephonyUI-8 (iOS 14–15)", "TelephonyUI-8 (iOS 14–15)", "TelephonyUI-8 (iOS 14–15)"),
        "Universal (All)": ("شامل (الكل)", "گشتی (هەموو)", "Gerdûnî (Hemû)"),
        "System Language": ("لغة النظام", "زمانی سیستەم", "Zimanê pergalê"),
        "Font Weight / Style": ("وزن / نمط الخط", "کێش / شێوازی فۆنت", "Giranî / şêwaza fontê"),
        "Universal mode flashes ~600 files for all languages & Bold text. Selecting a specific language (e.g. Ukrainian) speeds up flashing dramatically.": ("الوضع الشامل ينفذ نحو 600 ملف لكل اللغات والنص العريض. اختيار لغة محددة (مثل الأوكرانية) يسرّع التنفيذ كثيراً.", "دۆخی گشتی نزیکەی ٦٠٠ فایل بۆ هەموو زمانەکان و نووسینی ئەستوور دەنووسێت. هەڵبژاردنی زمانێکی دیاریکراو (وەک ئۆکرانی) نووسین زۆر خێراتر دەکات.", "Moda gerdûnî nêzî 600 pelan ji bo hemû zimanan û nivîsa stûr dinivîsîne. Hilbijartina zimanekî taybet (mînak Ukraynî) sepandinê gelek bilind dike."),
        "Slice Mode": ("وضع التقطيع", "دۆخی بڕین", "Moda perçekirinê"),
        "Export .passthm...": ("تصدير .passthm...", "دەرهێنانی .passthm...", "Derxistina .passthm..."),
        "Clear All": ("مسح الكل", "هەموو پاک بکەرەوە", "Hemûyan paqij bike"),
        "Poster Image": ("صورة الملصق", "وێنەی پۆستەر", "Wêneya posterê"),
        "Slicing Style": ("نمط التقطيع", "شێوازی بڕین", "Şêwaza perçekirinê"),
        "Seamless Poster": ("ملصق متصل", "پۆستەری بەردەوام", "Posterê bêpişk"),
        "Circle Buttons": ("أزرار دائرية", "دوگمەی بازنەیی", "Bişkojkên dorpêç"),
        "Zoom & Framing": ("التكبير والإطار", "زووم و چوارچێوە", "Zoom û çarçove"),
        "Reset Position": ("إعادة الموضع", "گەڕاندنەوەی شوێن", "Cih vegerîne"),
        "Drag anywhere on the dialer preview to reposition": ("اسحب في أي مكان على معاينة لوحة الأرقام لتغيير الموضع", "لەسەر پێشبینینی دایالەرەکە ڕابکێشە بۆ گۆڕینی شوێن", "Li ser pêşdîtina dialerê bikişîne da ku cih biguherî"),
        "Individual Keys": ("أزرار فردية", "دوگمە تاکەکان", "Bişkojkên takekes"),
        "Tap a button row to assign a custom image.": ("اضغط صف زر لتعيين صورة مخصصة.", "دەستی بنێ بە ڕیزی دوگمەیەک بۆ دانانی وێنەیەکی تایبەت.", "Rêzeke bişkojkê bikirtîne da ku wêneyekî taybet destnîşan bikî."),
        "Drag preview to reposition": ("اسحب المعاينة لتغيير الموضع", "پێشبینین ڕابکێشە بۆ گۆڕینی شوێن", "Pêşdîtinê bikişîne da ku cih biguherî"),
        "PosterBoard container will be auto-detected automatically on flash.": ("سيُكتشف حاوي PosterBoard تلقائياً عند التنفيذ.", "کۆنتەینەری PosterBoard لە کاتی نووسیندا خۆکارانە دەدۆزرێتەوە.", "Konteynera PosterBoard di dema sepandinê de bixweber tê dîtin."),
        "Target: PosterBoard container detected ✅": ("الهدف: تم اكتشاف حاوي PosterBoard ✅", "ئامانج: کۆنتەینەری PosterBoard دۆزرایەوە ✅", "Armanc: Konteynera PosterBoard hat dîtin ✅"),
        "Force PosterBoard Cache Refresh": ("فرض تحديث ذاكرة PosterBoard", "ناچارکردنی نوێکردنەوەی کاشی PosterBoard", "Nûkirina kaşa PosterBoard bi zorê bike"),
        "Resets file protections so iOS re-indexes wallpapers immediately": ("يعيد ضبط حماية الملفات ليفهرس iOS الخلفيات فوراً", "پاراستنی فایلەکان ڕێک دەخاتەوە تا iOS یەکسەر ڕاستەوخۆ وێنەی پشتەوە ئیندێکس بکات", "Parastina pelan ji nû ve saz dike da ku iOS tavilê wallpaperan indeks bike"),
        "Wallpapers Gallery": ("معرض الخلفيات", "گەلەریی وێنەی پشتەوە", "Galeriya wallpaperan"),
        "No .tendies wallpapers loaded yet": ("لم يتم تحميل خلفيات .tendies بعد", "هێشتا هیچ وێنەی .tendies بار نەکراوە", "Hê tu wallpaperên .tendies nehatine barkirin"),
        "Tap 'Choose .tendies from Files' or copy wallpapers into On My iPhone › Mirsa.": ("اضغط «Choose .tendies from Files» أو انسخ الخلفيات إلى On My iPhone › Mirsa.", "«Choose .tendies from Files» دابگرە یان وێنەکان کۆپی بکە بۆ On My iPhone › Mirsa.", "«Choose .tendies from Files» bikirtîne an wallpaperan kopî bike ser On My iPhone › Mirsa."),
        "Flashing Wallpapers…": ("جارٍ تنفيذ الخلفيات…", "وێنەکانی پشتەوە دەنووسرێن…", "Wallpaper têne sepandin…"),
        "Respring (NeoSpring)": ("إعادة تشغيل الواجهة (NeoSpring)", "ڕیسپرینگ (NeoSpring)", "Respring (NeoSpring)"),
        "Flashing will automatically trigger NeoSpring to respring the device and apply your new wallpapers.": ("سيشغّل التنفيذ NeoSpring تلقائياً لإعادة تشغيل الواجهة وتطبيق خلفياتك الجديدة.", "نووسین خۆکارانە NeoSpring کار پێدەکات بۆ ڕیسپرینگی ئامێر و جێبەجێکردنی وێنە نوێیەکان.", "Sepandin wê NeoSpring bixweber bixebitîne da ku cihaz respring bike û wallpaperên nû bisepîne."),
        "Wallpapers": ("الخلفيات", "وێنەی پشتەوە", "Wallpaper"),
        "Information": ("معلومات", "زانیاری", "Agahî"),
        "Photo crop": ("قص الصورة", "بڕینی وێنە", "Birîna wêneyê"),
        "Move photo left": ("تحريك الصورة لليسار", "وێنە بجوڵێنە بۆ چەپ", "Wêne ber bi çepê ve bilivîne"),
        "Move photo right": ("تحريك الصورة لليمين", "وێنە بجوڵێنە بۆ ڕاست", "Wêne ber bi rastê ve bilivîne"),
        "Move photo up": ("تحريك الصورة للأعلى", "وێنە بجوڵێنە بۆ سەرەوە", "Wêne ber bi jor ve bilivîne"),
        "Move photo down": ("تحريك الصورة للأسفل", "وێنە بجوڵێنە بۆ خوارەوە", "Wêne ber bi jêr ve bilivîne"),
        "Drag to position. Pinch to zoom.": ("اسحب لتحديد الموضع. اقرص للتكبير.", "ڕابکێشە بۆ دیاریکردنی شوێن. بپێچە بۆ گەورەکردن.", "Bikişîne da ku cih diyar bikî. Bişkîne da ku mezin bikî."),
        "Zoom": ("تكبير", "زووم", "Zoom"),
        "Reset": ("إعادة ضبط", "ڕێکخستنەوە", "Vegerîne"),
        "Adjust Photo": ("ضبط الصورة", "ڕێکخستنی وێنە", "Wêneyê eyar bike"),
        "Back": ("رجوع", "گەڕانەوە", "Paş"),
        "Use Photo": ("استخدام الصورة", "بەکارهێنانی وێنە", "Wêneyê bi kar bîne"),
    ]
}

/// Arabic-aware count labels (patch #7): Arabic uses one/dual/few (3-10)/
/// many (11+) forms; the other languages use simple singular/plural.
/// Numbers group with commas and Western digits, like the signed-bundles
/// lines in the signing log.
enum MirsaCountNoun {
    case file, item, modification
}

extension MirsaTr {
    static func count(_ n: Int, _ noun: MirsaCountNoun) -> String {
        let grouped = countFormatter.string(from: NSNumber(value: n)) ?? "\(n)"
        switch AppLanguageStore.shared.current {
        case .arabic:
            switch (noun, n) {
            case (.file, 1): return "ملف واحد"
            case (.file, 2): return "ملفان"
            case (.file, 3...10): return "\(grouped) ملفات"
            case (.file, _): return "\(grouped) ملف"
            case (.item, 1): return "عنصر واحد"
            case (.item, 2): return "عنصران"
            case (.item, 3...10): return "\(grouped) عناصر"
            case (.item, _): return "\(grouped) عنصر"
            case (.modification, 1): return "تعديل واحد"
            case (.modification, 2): return "تعديلان"
            case (.modification, 3...10): return "\(grouped) تعديلات"
            case (.modification, _): return "\(grouped) تعديل"
            }
        case .english:
            switch noun {
            case .file: return n == 1 ? "1 file" : "\(grouped) files"
            case .item: return n == 1 ? "1 item" : "\(grouped) items"
            case .modification: return n == 1 ? "1 modification" : "\(grouped) modifications"
            }
        case .german:
            switch noun {
            case .file: return n == 1 ? "1 Datei" : "\(grouped) Dateien"
            case .item: return n == 1 ? "1 Element" : "\(grouped) Elemente"
            case .modification: return n == 1 ? "1 Änderung" : "\(grouped) Änderungen"
            }
        case .sorani:
            switch noun {
            case .file: return "\(grouped) فایل"
            case .item: return "\(grouped) بابەت"
            case .modification: return "\(grouped) گۆڕانکاری"
            }
        case .kurmanji:
            switch noun {
            case .file: return "\(grouped) pel"
            case .item: return "\(grouped) babet"
            case .modification: return "\(grouped) guhertin"
            }
        }
    }

    /// Grouping with commas and Western digits, built per call (a stored
    /// static is not allowed in an extension; counts render a few times
    /// per screen, never in a loop).
    private static var countFormatter: NumberFormatter {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        return f
    }
}
