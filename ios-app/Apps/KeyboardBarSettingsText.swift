import Foundation

enum KeyboardBarSettingsText {
    static func label(_ key: String) -> String {
        switch key {
        case "tools": return tr5("Tools only", "الأدوات فقط", de: "Nur Werkzeuge", ckb: "تەنها ئامراز", kmr: "Tenê amûr")
        case "emoji": return tr5("Emoji only", "الإيموجي فقط", de: "Nur Emoji", ckb: "تەنها ئیمۆجی", kmr: "Tenê emoji")
        case "both": return tr5("Both", "الاثنان", de: "Beides", ckb: "هەردووک", kmr: "Herdu")
        case "single": return tr5("One bar", "شريط واحد", de: "Eine Leiste", ckb: "یەک ستوون", kmr: "Darikek")
        case "double": return tr5("Two bars", "شريطين", de: "Zwei Leisten", ckb: "دوو ستوون", kmr: "Du darik")
        case "icons": return tr5("Icons", "أيقونات", de: "Symbole", ckb: "وێنۆچکە", kmr: "Îkon")
        case "text": return tr5("Text", "كتابة", de: "Text", ckb: "نووسین", kmr: "Nivîs")
        case "automatic": return tr5("Automatic", "تلقائي", de: "Automatisch", ckb: "خۆکار", kmr: "Bixweber")
        case "purple": return tr5("Mirsa purple", "بنفسجي مرسى", de: "Mirsa-Violett", ckb: "مۆری میرسە", kmr: "Binefşê Mirsa")
        case "adaptive": return tr5("Match keyboard", "مثل الكيبورد", de: "Wie Tastatur", ckb: "وەک کیبۆرد", kmr: "Li gor klavyeyê")
        case "custom": return tr5("Custom color", "لون مخصص", de: "Eigene Farbe", ckb: "ڕەنگی تایبەت", kmr: "Rengê taybet")
        case "glass": return tr5("Glass", "زجاج", de: "Glas", ckb: "شووشە", kmr: "Cam")
        case "selectAll": return tr5("Select all", "تحديد الكل", de: "Alles auswählen", ckb: "هەموو دیاری بکە", kmr: "Hemûyan hilbijêre")
        case "cut": return tr5("Cut", "قص", de: "Ausschneiden", ckb: "بڕین", kmr: "Bibire")
        case "copy": return tr5("Copy", "نسخ", de: "Kopieren", ckb: "لەبەرگرتنەوە", kmr: "Kopî bike")
        case "paste": return tr5("Paste", "لصق", de: "Einsetzen", ckb: "لکاندن", kmr: "Pêve bike")
        case "undo": return tr5("Undo", "تراجع", de: "Widerrufen", ckb: "گەڕانەوە", kmr: "Vegerîne")
        case "redo": return tr5("Redo", "إعادة", de: "Wiederholen", ckb: "دووبارەکردنەوە", kmr: "Dubare bike")
        case "left": return tr5("Cursor left", "المؤشر لليسار", de: "Cursor nach links", ckb: "نیشاندەر چەپ", kmr: "Nîşander çep")
        case "right": return tr5("Cursor right", "المؤشر لليمين", de: "Cursor nach rechts", ckb: "نیشاندەر ڕاست", kmr: "Nîşander rast")
        case "start": return tr5("Document start", "بداية النص", de: "Textanfang", ckb: "سەرەتای دەق", kmr: "Destpêka nivîsê")
        case "end": return tr5("Document end", "نهاية النص", de: "Textende", ckb: "کۆتایی دەق", kmr: "Dawiya nivîsê")
        case "snippets": return tr5("Quick text", "نصوص سريعة", de: "Schnelltexte", ckb: "دەقی خێرا", kmr: "Nivîsên bilez")
        case "allowEngines": return tr5("Enable in detected game or custom engines", "تفعيل بمحركات الألعاب والواجهات المخصصة المكتشفة", de: "In erkannten Spiel- oder eigenen Engines aktivieren", ckb: "چالاککردن لە بزوێنەرە دۆزراوەکانی یاری و ڕووکار", kmr: "Di motorên lîstik û yên taybet ên hatine dîtin çalak bike")
        default: return key
        }
    }
}
