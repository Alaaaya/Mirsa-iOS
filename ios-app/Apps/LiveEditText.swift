import Foundation

enum LiveEditText {
 static func text(_ key: String) -> String {
 let column: Int
 switch AppLanguageStore.snapshot {
 case .english: column = 0
 case .arabic: column = 1
 case .german: column = 2
 case .kurmanji: column = 3
 case .sorani: column = 4
 }
 return values[key]?[column] ?? key
 }
 static let values: [String: [String]] = [
"live": ["Live edit", "تعديل حي", "Live bearbeiten", "Guherandina zindî", "دەستکاری ڕاستەوخۆ"],
"addons": ["Add-ons", "إضافات", "Erweiterungen", "Pêvek", "زیادکراوەکان"],
"edit": ["Select", "اختيار", "Auswählen", "Hilbijêre", "هەڵبژاردن"],
"edits": ["Saved edits", "التعديلات", "Änderungen", "Guherandin", "دەستکارییەکان"],
"advanced": ["Advanced", "وضع متقدم", "Erweitert", "Pêşketî", "پێشکەوتوو"],
"done": ["Done", "تم", "Fertig", "Qediya", "تەواو"],
"cancel": ["Cancel", "إلغاء", "Abbrechen", "Betal", "هەڵوەشاندنەوە"],
"save": ["Save", "حفظ", "Speichern", "Tomar", "پاشەکەوت"],
"delete": ["Delete", "حذف", "Löschen", "Jê bibe", "سڕینەوە"],
"confirm": ["Delete permanently?", "حذف نهائي؟", "Dauerhaft löschen?", "Bi domdarî jê bibe?", "بە هەمیشەیی بسڕدرێتەوە؟"],
"authFailed": ["System authentication unavailable or access denied.", "مصادقة النظام مو متاحة أو الوصول مرفوض.", "Systemauthentifizierung nicht verfügbar oder Zugriff verweigert.", "Pejirandina pergalê tune an gihîştin hate redkirin.", "پشتڕاستکردنەوەی سیستەم بەردەست نییە یان دەستگەیشتن ڕەتکرایەوە."],
"authenticate": ["Authenticate to reveal local app data", "تأكد من هويتك لعرض بيانات التطبيق المحلية", "Zum Anzeigen lokaler App-Daten authentifizieren", "Ji bo nîşandana daneyên herêmî nasnameya xwe piştrast bike", "ناسنامەت پشتڕاست بکەرەوە بۆ پیشاندانی داتای ناوخۆی ئەپ"],
"hide": ["Hide / show", "إخفاء أو إظهار", "Ausblenden / anzeigen", "Veşêre / nîşan bide", "شاردنەوە یان پیشاندان"],
"color": ["Background color (RRGGBB)", "لون الخلفية (RRGGBB)", "Hintergrundfarbe (RRGGBB)", "Rengê paşperdeyê (RRGGBB)", "ڕەنگی پاشبنەما (RRGGBB)"],
"size": ["Font size (6 to 120)", "حجم الخط (6 إلى 120)", "Schriftgröße (6 bis 120)", "Mezinahiya nivîsê (6 heta 120)", "قەبارەی نووسین (6 تا 120)"],
"alpha": ["Opacity (0 to 1)", "الشفافية (0 إلى 1)", "Deckkraft (0 bis 1)", "Nedîtbarî (0 heta 1)", "ناڕوونی (0 تا 1)"],
"radius": ["Corner radius (0 to 100)", "استدارة الزوايا (0 إلى 100)", "Eckenradius (0 bis 100)", "Giroveriya quncikan (0 heta 100)", "بازنەی گۆشەکان (0 تا 100)"],
"reset": ["Reset to original", "استعادة الأصل للعنصر", "Original wiederherstellen", "Vegere eslê", "گەڕاندنەوەی ڕەسەن"],
"limit": ["Limit reached.", "وصلنا للحد المسموح.", "Grenze erreicht.", "Sînor gihîşt.", "گەیشتە سنوور."],
"unsupported": ["Not supported here. Text editing supports non-input UIKit labels only.", "مو مدعوم هون. تعديل النص بس لعناوين UIKit، مو لحقول الإدخال.", "Hier nicht unterstützt. Textänderungen nur für UIKit-Labels, nicht Eingabefelder.", "Li vir nayê piştgirîkirin. Nivîs tenê di etîketên UIKit de tê guherandin.", "لێرە پشتگیری ناکرێت. دەستکاری دەق تەنها بۆ ناونیشانەکانی UIKitـە نە خانەکانی نووسین."],
"invalid": ["Invalid input or edit set.", "القيمة أو ملف التعديلات مو صالح.", "Ungültige Eingabe oder Änderungsdatei.", "Têketin an guherandin ne derbasdar e.", "بەها یان فایلی دەستکاری نادروستە."],
"tap": ["Tap an element behind this toolbar. UIKit only.", "اكبس عنصر ورا الشريط. بس UIKit مدعوم.", "Element hinter dieser Leiste antippen. Nur UIKit.", "Li hêmanekê li pişt vê darikê bike. Tenê UIKit.", "لەسەر توخمێک لە پشت ئەم ئامرازە بدە. تەنها UIKit."],
"export": ["Export edits", "تصدير التعديلات", "Änderungen exportieren", "Guherandinan derxe", "هەناردەکردنی دەستکاری"],
"import": ["Import edits", "استيراد التعديلات", "Änderungen importieren", "Guherandinan bîne", "هاوردەکردنی دەستکاری"],
"imported": ["Imported, all edits disabled. Enable each one manually.", "تم الاستيراد والتعديلات مطفية. شغّل كل تعديل لحاله.", "Importiert, alle Änderungen deaktiviert. Einzeln aktivieren.", "Hat anîn, hemû guherandin girtî ne. Yek bi yek veke.", "هاوردەکرا، هەموو دەستکارییەکان ناچالاکن. یەک بە یەک چالاکیان بکە."],
"missing": ["Not found", "ما لقيتو", "Nicht gefunden", "Nehat dîtin", "نەدۆزرایەوە"],
"toggle": ["Enable / disable", "تشغيل أو إطفاء", "Aktivieren / deaktivieren", "Veke / bigire", "چالاک یان ناچالاک"],
"hierarchy": ["View hierarchy", "شجرة العناصر", "Ansichtshierarchie", "Dara hêmanan", "دارەی توخمەکان"],
"network": ["Network log", "سجل الشبكة", "Netzwerkprotokoll", "Tomara torê", "تۆماری تۆڕ"],
"files": ["App files", "ملفات التطبيق", "App-Dateien", "Pelên sepanê", "فایلەکانی ئەپ"],
"defaults": ["Preferences", "تفضيلات التطبيق", "Einstellungen", "Vebijark", "هەڵبژاردەکان"],
"keychain": ["Keychain", "سلسلة المفاتيح", "Schlüsselbund", "Keychain", "زنجیرەی کلیل"],
"coverage": ["Coverage and limits", "الدعم والحدود", "Umfang und Grenzen", "Piştgirî û sînor", "پشتگیری و سنوور"],
"protected": ["Account-protected or unsafe path. Access is disabled.", "المسار محمي بحساب أو مو آمن، الوصول معطّل.", "Kontogeschützter oder unsicherer Pfad. Zugriff deaktiviert.", "Rê parastî ye an ne ewle ye. Gihîştin girtî ye.", "ڕێڕەو بە هەژمار پارێزراوە یان ناسەلامەتە. دەستگەیشتن ناچالاکە."],
"view": ["View", "عرض", "Anzeigen", "Bibîne", "پیشاندان"],
"share": ["Share", "مشاركة", "Teilen", "Parve bike", "هاوبەشکردن"],
"capture": ["Capture (local only)", "تسجيل (محلي بس)", "Aufzeichnen (nur lokal)", "Tomar (tenê herêmî)", "تۆمارکردن (تەنها ناوخۆ)"],
"reveal": ["Reveal for 30 seconds (authenticate)", "كشف لـ30 ثانية (مصادقة)", "30 Sekunden anzeigen (Authentifizierung)", "30 çirke eşkere bike (pejirandin)", "ئاشکراکردن بۆ 30 چرکە (پشتڕاستکردنەوە)"],
"clear": ["Clear log", "مسح السجل", "Protokoll leeren", "Tomarê paqij bike", "پاککردنەوەی تۆمار"],
"revealScope": ["Future requests only, for 30 seconds. Secrets never leave this process.", "بس الطلبات الجاية لمدة30 ثانية. الأسرار ما بتطلع من التطبيق.", "Nur zukünftige Anfragen, für 30 Sekunden. Keine Übertragung von Geheimnissen.", "Tenê daxwazên nû ji bo 30 çirkeyan. Nihênî ji sepanê dernakevin.", "تەنها داواکاری داهاتوو بۆ30 چرکە. نهێنی لە ئەپەکە دەرناچێت."],
"networkScope": ["Records completion-handler URLSession data tasks only. Off in background. 40 entries, up to 8 KB per body. URLs, headers and bodies redacted by default.", "بيسجل بس URLSession data tasks يلي إلها completion handler. بيتوقف بالخلفية.40 طلب، ولحد8KB لكل جسم. الروابط والترويسات والمحتوى مخفيين افتراضياً.", "Erfasst nur URLSession-Datentasks mit Completion-Handler. Im Hintergrund aus. 40 Einträge, bis 8 KB je Body. URLs, Header und Inhalte standardmäßig verborgen.", "Tenê data taskên URLSession bi completion handler tomar dike. Di paşperdeyê de tê girtin. 40 tomar, her body heta 8 KB. URL û header û body bi xweber veşartî ne.", "تەنها data taskـەکانی URLSession بە completion handler تۆمار دەکات. لە پاشبنەما دەوەستێت.40 تۆمار و تا8KB بۆ هەر ناوەڕۆکێک. بەستەر و سەردێڕ و ناوەڕۆک بە بنەڕەت شاراوەن."],
"limitations": ["UIKit views only, no promise for SwiftUI, web, canvas or custom drawing. Edits are version-scoped and unmatched paths are inactive. Files exclude account stores, credentials, cookies and preferences. Keychain lists only app-default password items allowed by current entitlements; system access controls still apply.", "بس عناصر UIKit، مو مضمون لـSwiftUI أو الويب أو الرسم المخصص. التعديلات خاصة بإصدار التطبيق والمسارات غير المطابقة ما بتشتغل. الملفات بتستثني مخازن الحسابات وبيانات الدخول والكوكيز والتفضيلات. سلسلة المفاتيح بس عناصر كلمات السر المسموحة للتطبيق بتوقيعه الحالي، وحماية النظام بتضل شغالة.", "Nur UIKit, keine Zusage für SwiftUI, Web oder eigene Zeichnungen. Änderungen gelten je App-Version; unbekannte Pfade bleiben inaktiv. Dateien schließen Kontospeicher, Zugangsdaten, Cookies und Einstellungen aus. Schlüsselbund nur Passwortobjekte der Standardgruppe dieser App, soweit die aktuellen Berechtigungen es erlauben. Systemschutz bleibt aktiv.", "Tenê UIKit, ne soza SwiftUI, web an xêzkirina taybet. Guherandin ji bo guhertoya sepanê ne. Rêyên nedîtî neçalak in. Pelên hesaban, şîfre, cookie û vebijarkan girtî ne. Keychain tenê tiştên şîfre yên koma standard a sepanê bi destûrên heyî nîşan dide. Parastina pergalê dimîne.", "تەنها UIKit، بەڵێن نییە بۆ SwiftUI یان وێب یان وێنەکێشانی تایبەت. دەستکاری بۆ وەشانی ئەپە و ڕێڕەوی نەدۆزراو ناچالاکە. فایلەکان کۆگای هەژمار و وشەی نهێنی و کوکی و هەڵبژاردەکان ناگرێتەوە. زنجیرەی کلیل تەنها بڕگە ڕێپێدراوەکانی کۆمەڵەی بنەڕەتی ئەپ پیشان دەدات. پاراستنی سیستەم بەردەوامە."],
"policy": ["Three-finger double tap. UIKit selection and local advanced tools. Re-sign with this off to remove. No SwiftUI or web coverage promised.", "نقرتين بتلات أصابع. اختيار عناصر UIKit وأدوات متقدمة محلية. وقّع وهو طافي لتشيله. مو مضمون لـSwiftUI أو الويب.", "Mit drei Fingern doppelt tippen. UIKit-Auswahl und lokale erweiterte Werkzeuge. Zum Entfernen ausgeschaltet neu signieren. Keine Zusage für SwiftUI oder Web.", "Bi sê tiliyan du caran li hev bixe. Hilbijartina UIKit û amûrên herêmî. Ji bo rakirinê girtî ji nû ve îmze bike. Soza SwiftUI an web tune.", "دوو جار بە سێ پەنجە لێبدە. هەڵبژاردنی UIKit و ئامرازە پێشکەوتووە ناوخۆییەکان. بۆ لابردن بە ناچالاکی واژۆ بکەرەوە. بەڵێن نییە بۆSwiftUI یان وێب."],
"missingLibrary": ["Live edit library is unavailable or could not be verified. No IPA exported.", "مكتبة التعديل الحي مو متاحة أو فشل التحقق، ما تم تصدير IPA.", "Live-Bearbeitungsbibliothek fehlt oder ist ungültig. Keine IPA exportiert.", "Pirtûkxaneya guherandina zindî tune an nehat piştrastkirin. IPA nehat derxistin.", "کتێبخانەی دەستکاری بەردەست نییە یان پشتڕاست نەکرایەوە. IPA هەناردە نەکرا."],
"text": ["Text", "نص العنصر", "Text", "Nivîs", "دەقی توخم"],
"underFinger": ["Views under finger", "العناصر تحت إصبعك", "Elemente unter dem Finger", "Hêmanên bin tilî", "توخمەکانی ژێر پەنجە"],
"parent": ["Parent view", "العنصر الأب", "Übergeordnetes Element", "Hêmana jorîn", "توخمی باوان"],
"children": ["Child views", "العناصر الداخلية", "Untergeordnete Elemente", "Hêmanên hundir", "توخمە ناوەکییەکان"],
"placeholder": ["Placeholder", "النص التوضيحي", "Platzhalter", "Nivîsa raveker", "دەقی ڕوونکەرەوە"],
"selectView": ["Select", "تحديد", "Auswahl", "Hilbijêre", "هەڵبژاردن"],
"menu": ["Menu", "القائمة", "Menü", "Menu", "لیست"],
"move": ["Move", "تحريك", "Bewegen", "Bilezîne", "جوڵاندن"],
"dragBar": ["Drag the toolbar to move it.", "اسحب الشريط لتغيّر مكانه.", "Zum Verschieben die Leiste ziehen.", "Darê bikişîne da ku cihê wê biguherînî.", "شریتەکە ڕابکێشە بۆ جوڵاندنی."],
"explorer": ["Object explorer", "مستكشف العنصر", "Objektinspektor", "Lêkolînera hêmanê", "پشکنەری توخم"],
"metadata": ["Properties, ivars and methods", "الخصائص والمتغيرات والدوال", "Eigenschaften, Ivars und Methoden", "Taybetmendî, ivar û rêbaz", "تایبەتمەندی، گۆڕاو و میتۆد"],
"frame": ["Frame (x,y,width,height)", "الإطار (x,y,عرض,ارتفاع)", "Rahmen (x,y,Breite,Höhe)", "Çarçove (x,y,firehî,bilindahî)", "چوارچێوە (x,y,پانی,بەرزی)"],
"objects": ["Observed live objects", "العناصر الحية المرصودة", "Beobachtete aktive Objekte", "Hêmanên zindî yên dîtî", "توخمە زیندووە بینراوەکان"],
"objectsCoverage": ["Bounded weak registry of observed UIKit views only. Not a full process heap. Metadata is read-only; no method execution or private ivar access.", "سجل محدود وضعيف للعناصر المرصودة من UIKit فقط، مو كل ذاكرة التطبيق. بيانات الخصائص والدوال للعرض فقط بلا تنفيذ أو قراءة متغيرات خاصة.", "Begrenztes schwaches Register beobachteter UIKit-Ansichten. Kein vollständiger Prozess-Heap. Metadaten nur lesbar, keine Methodenausführung oder privaten Ivar-Zugriffe.", "Tomara qels û bisînor a dîmenên UIKit yên dîtî tenê. Ne hemû bîra pêvajoyê ye. Metadata tenê ji bo xwendinê ye.", "تەنیا تۆمارێکی سنوورداری لاوازی دیمەنە بینراوەکانی UIKit ـە، نەک هەموو بیرگەی پرۆسە. زانیارییەکان تەنیا بۆ خوێندنەوەن."],
"apply": ["Apply", "تطبيق", "Anwenden", "Bicîh bîne", "جێبەجێکردن"],
"emptyLog": ["Log is empty", "السجل فاضي", "Protokoll ist leer", "Tomar vala ye", "تۆمارەکە بەتاڵە"],
"fileLog": ["File log", "سجل الملفات", "Dateiprotokoll", "Tomara pelan", "تۆماری فایل"],
"fileLogOff": ["File logging off", "تسجيل الملفات مطفي", "Dateiprotokoll aus", "Tomara pelan girtî ye", "تۆمارکردنی فایل ناچالاکە"],
"fileLogOn": ["File logging on", "تسجيل الملفات شغال", "Dateiprotokoll ein", "Tomara pelan vekirî ye", "تۆمارکردنی فایل چالاکە"],
"fontBold": ["Bold", "عريض", "Fett", "Stûr", "قەڵەو"],
"fontMono": ["Monospaced", "أحادي المسافة", "Monospace", "Monospace", "مۆنۆسپەیس"],
"fontName": ["Font", "الخط", "Schrift", "Tîp", "فۆنت"],
"fontRounded": ["Rounded", "مستدير", "Abgerundet", "Girover", "خڕ"],
"fontSerif": ["Serif", "مذيل", "Serif", "Serif", "سێریف"],
"fontSystem": ["System", "النظام", "System", "Sîstem", "سیستەم"],
"textColor": ["Text color", "لون النص", "Textfarbe", "Rengê nivîsê", "ڕەنگی دەق"],
"resetAll": ["Reset all on this screen", "استعادة الكل في هذه الشاشة", "Alles auf diesem Bildschirm zurücksetzen", "Hemû li vê ekranê vegerîne", "گەڕاندنەوەی هەمووی لەم شاشەیە"]
 ]
}
