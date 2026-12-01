import Foundation

extension MirsaTr {
    static func ft(_ en: String, _ args: CVarArg...) -> String {
        var s = german(en)
        if let t = fileTools[en] {
            switch AppLanguageStore.shared.current {
            case .english: s = en
            case .german: s = deByEnglish[en] ?? en
            case .arabic: s = t.0
            case .sorani: s = t.1
            case .kurmanji: s = t.2
            }
        }
        return args.isEmpty ? s : String(format: s, arguments: args)
    }

    static let fileTools: [String: (String, String, String)] = [
        "%d edited": ("%d بايت معدل", "%d edited", "%d edited"),
        "%d lines": ("%d سطر", "%d دێڕ", "%d rêz"),
        "%d matches": ("%d نتيجة", "%d گونجان", "%d lihevhatin"),
        "%d methods · %d protocols": ("%d ميثود · %d بروتوكول", "%d methods · %d protocols", "%d methods · %d protocols"),
        "Added to Projects — open it there to sign it.": ("انضاف للمشاريع — افتحو من شاشة المشاريع ووقّعو.", "Added to Projects — open it there to sign it.", "Added to Projects — open it there to sign it."),
        "Added to the app library (Projects).": ("انضاف لمكتبة التطبيقات (المشاريع).", "Added to the app library (Projects).", "Added to the app library (Projects)."),
        "Architectures": ("المعماريات", "تەلارسازییەکان", "Mîmarî"),
        "Class dump": ("Class Dump", "Class Dump", "Class Dump"),
        "Class dump unavailable": ("الـClass Dump غير متاح", "Class dump unavailable", "Class dump unavailable"),
        "Close": ("إغلاق", "Close", "Close"),
        "Code signature": ("توقيع الكود", "واژۆی کۆد", "Îmzeya kodê"),
        "Compress to zip": ("ضغط إلى zip", "پەستاندن بۆ zip", "Bike zip"),
        "Copied": ("تم النسخ", "Copied", "Copied"),
        "Copy": ("نسخ", "لەبەرگرتنەوە", "Kopî bike"),
        "Create": ("إنشاء", "دروستکردن", "Çêke"),
        "Cut": ("قص", "بڕین", "Bibire"),
        "Delete": ("حذف", "Delete", "Delete"),
        "Encrypted (cryptid %d)": ("مشفّر (cryptid %d)", "ڕەمزکراو (cryptid %d)", "Şîfrekirî (cryptid %d)"),
        "Encryption": ("التشفير", "ڕەمزکردن", "Şîfrekirin"),
        "Enter 1-64 bytes as hex.": ("أدخل من 1 إلى 64 بايت بصيغة hex.", "١ بۆ ٦٤ بایت بە hex بنووسە.", "1 heta 64 bayt wekî hex binivîse."),
        "Extract here": ("فك الضغط هنا", "لێرە بیکەرەوە", "Li vir derxe"),
        "File is too large for the hex editor (max 8 MB).": ("الملف كبير جداً لمحرر hex (الحد 8 ميغا).", "فایلەکە زۆر گەورەیە بۆ دەستکاری hex (زۆرینە ٨ مێگا).", "Pelê ji bo edîtora hex pir mezin e (herî zêde 8 MB)."),
        "Find hex (e.g. DE AD BE EF) or text": ("ابحث عن hex (مثل DE AD BE EF) أو نص", "hex (وەک DE AD BE EF) یان دەق بدۆزەرەوە", "Hex (mînak DE AD BE EF) an nivîs bibîne"),
        "Find": ("بحث", "دۆزینەوە", "Bibîne"),
        "Go": ("انتقال", "Go", "Go"),
        "Hex editor": ("محرر Hex", "دەستکاری Hex", "Edîtora Hex"),
        "Import file": ("استيراد ملف", "هێنانی فایل", "Pelê têxe"),
        "Import to app library": ("استيراد لمكتبة التطبيقات", "Import to app library", "Import to app library"),
        "Install": ("تثبيت", "Install", "Install"),
        "iOS installer opened — finish the install on screen.": ("انفتح مثبّت iOS — كمّل التثبيت من الشاشة.", "iOS installer opened — finish the install on screen.", "iOS installer opened — finish the install on screen."),
        "Libraries": ("المكتبات", "کتێبخانەکان", "Pirtûkxane"),
        "Mach-O info": ("معلومات Mach-O", "زانیاری Mach-O", "Agahiyên Mach-O"),
        "Minimum OS": ("أقل إصدار نظام", "کەمترین سیستەم", "Guhertoya herî kêm a pergalê"),
        "New file": ("ملف جديد", "فایلی نوێ", "Pelê nû"),
        "New folder": ("مجلد جديد", "بوخچەی نوێ", "Peldanka nû"),
        "No Objective-C classes in this binary.": ("ما في كلاسات Objective-C بهالملف.", "No Objective-C classes in this binary.", "No Objective-C classes in this binary."),
        "None": ("لا يوجد", "هیچ", "Tune"),
        "Not a Mach-O executable or dylib.": ("مو ملف Mach-O تنفيذي ولا dylib.", "Not a Mach-O executable or dylib.", "Not a Mach-O executable or dylib."),
        "Not a valid Mach-O file.": ("ليس ملف Mach-O صالحاً.", "فایلی Mach-O دروست نییە.", "Pelê Mach-O ya derbasdar nîne."),
        "Not encrypted": ("غير مشفّر", "ڕەمزکراو نییە", "Şîfrekirî nîne"),
        "Not found.": ("لم يتم العثور عليه.", "نەدۆزرایەوە.", "Nehat dîtin."),
        "Offset out of range.": ("الـoffset برّا حدود الملف.", "Offset out of range.", "Offset out of range."),
        "Package as IPA": ("تكوين حزمة IPA", "Package as IPA", "Package as IPA"),
        "Page %d of %d": ("صفحة %d من %d", "Page %d of %d", "Page %d of %d"),
        "Past the end of the file.": ("بعد نهاية الملف.", "لە دوای کۆتایی فایلەکە.", "Ji dawiya pelê wêdetir."),
        "Paste here": ("لصق هنا", "لێرە بیلکێنە", "Li vir bixe"),
        "Platform": ("المنصة", "پلاتفۆرم", "Platform"),
        "Present": ("موجود", "هەیە", "Heye"),
        "Reading classes…": ("عم نقرأ الكلاسات…", "Reading classes…", "Reading classes…"),
        "Replace all": ("استبدال الكل", "هەموو بگۆڕە", "Hemûyan biguherîne"),
        "Replace with": ("استبدال بـ", "بگۆڕە بە", "Biguherîne bi"),
        "Save": ("حفظ", "پاشەکەوتکردن", "Tomar bike"),
        "Save a copy": ("حفظ نسخة", "Save a copy", "Save a copy"),
        "Saved %@": ("انحفظ %@", "Saved %@", "Saved %@"),
        "Search classes and methods": ("ابحث بالكلاسات والميثودز", "Search classes and methods", "Search classes and methods"),
        "Search files": ("ابحث في الملفات", "فایلەکان بگەڕێ", "Di pelan de bigere"),
        "Search inside text files": ("ابحث داخل الملفات النصية", "لەناو فایلە دەقییەکان بگەڕێ", "Di pelên nivîsê de bigere"),
        "Search": ("بحث", "گەڕان", "Lêgerîn"),
        "Set": ("تعيين", "دانان", "Danîn"),
        "Share": ("مشاركة", "Share", "Share"),
        "Share as .h": ("مشاركة كملف .h", "Share as .h", "Share as .h"),
        "Share as .zip": ("مشاركة كملف .zip", "Share as .zip", "Share as .zip"),
        "Showing the first %d results.": ("عرض أول %d نتيجة.", "یەکەمین %d ئەنجام پیشان دەدرێت.", "%d encamên pêşîn tên nîşandan."),
        "Sign": ("توقيع", "Sign", "Sign"),
        "Tap a byte": ("اضغط على بايت", "لەسەر بایتێک دابگرە", "Li bayteke bitikîne"),
        "This binary is FairPlay-encrypted, its classes cannot be read.": ("هالملف مشفّر بـFairPlay، ما بينقرأو كلاساتو.", "This binary is FairPlay-encrypted, its classes cannot be read.", "This binary is FairPlay-encrypted, its classes cannot be read."),
        "This XML is not well-formed.": ("هذا XML غير صحيح البنية.", "ئەم XML ـە ڕێکخراو نییە.", "Ev XML rast nehatiye çêkirin."),
        "This is not valid JSON; the app may fail to read it.": ("هذا JSON غير صالح، وقد يفشل التطبيق في قراءته.", "ئەمە JSONی دروست نییە؛ لەوانەیە ئەپەکە نەتوانێت بیخوێنێتەوە.", "Ev JSON ne derbasdar e; dibe ku sepan nikaribe bixwîne."),
        "Type": ("النوع", "جۆر", "Cure"),
        "Working…": ("جاري العمل…", "Working…", "Working…"),
    ]
}
