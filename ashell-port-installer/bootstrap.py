"""Pinned download-only preparation and explicit one-attempt a-Shell entry point."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import tempfile
import time
import shutil
import unicodedata
from urllib.parse import urlsplit
from urllib.request import Request, HTTPRedirectHandler, HTTPSHandler, ProxyHandler, build_opener
import zipfile
from contextlib import contextmanager

MAX_PACKAGE = 16 * 1024 * 1024
MAX_EXPANDED = 40 * 1024 * 1024
MAX_IPA = 80 * 1024 * 1024
HEX = re.compile(r"[0-9a-f]{64}")
COMMIT = re.compile(r"[0-9a-f]{40}")
ATTEMPT = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,95}")
_DIAG_ENDPOINT = "https://stupendously-permissively-tender-binturong.kitten.space/public/installer-diagnostic"


class BootstrapError(Exception):
    """Only fixed local vocabulary is printed for bootstrap failures."""


# Bootstrap runs before the verified payload can be imported. Its presentation
# uses only stdlib; the generated dictionary below is reviewed with the payload.
BOOTSTRAP_TRANSLATIONS = json.loads(r'''{
  "Python 3.9 or newer required": {
    "ar": "يلزم Python 3.9 أو أحدث",
    "de": "Python 3.9 oder neuer erforderlich",
    "ku": "Python 3.9 an nûtir pêwîst e",
    "ckb": "Python 3.9 یان نوێتر پێویستە"
  },
  "Symlink in package": {
    "ar": "توجد وصلة رمزية داخل الحزمة",
    "de": "Symbolischer Link im Paket",
    "ku": "Girêdana sembolîk di pakêtê de heye",
    "ckb": "بەستەری هێمایی لە پاکێجدا هەیە"
  },
  "Private directory permissions must be 0700": {
    "ar": "صلاحيات المجلد الخاص لازم تكون 0700",
    "de": "Berechtigungen des privaten Ordners müssen 0700 sein",
    "ku": "Destûrên peldanka taybet divê 0700 bin",
    "ckb": "ڕێگەپێدانەکانی بوخچەی تایبەت دەبێت 0700 بن"
  },
  "Symlink rejected": {
    "ar": "رُفضت الوصلة الرمزية",
    "de": "Symbolischer Link abgelehnt",
    "ku": "Girêdana sembolîk hat redkirin",
    "ckb": "بەستەری هێمایی ڕەت کرایەوە"
  },
  "Expected immutable Mirsa download URL": {
    "ar": "يلزم رابط تنزيل مرسى مثبّت على إصدار غير قابل للتغيير",
    "de": "Unveränderliche Mirsa-Download-URL erwartet",
    "ku": "Girêdana daxistina Mirsa ya neguherbar pêwîst e",
    "ckb": "بەستەری داگرتنی نەگۆڕی میرسا پێویستە"
  },
  "Invalid download digest": {
    "ar": "بصمة التنزيل غير صالحة",
    "de": "Ungültiger Download-Prüfwert",
    "ku": "Hesaba kontrolê ya daxistinê nederbasdar e",
    "ckb": "پەنجەمۆری داگرتن نادروستە"
  },
  "Cached file does not match pinned digest": {
    "ar": "الملف المحفوظ لا يطابق البصمة المثبّتة",
    "de": "Gespeicherte Datei stimmt nicht mit dem festgelegten Prüfwert überein",
    "ku": "Pela tomarkirî bi hesaba kontrolê ya sabît re lihev nayê",
    "ckb": "فایلی هەڵگیراو لەگەڵ پەنجەمۆری دیاریکراو ناگونجێت"
  },
  "Release descriptor digest mismatch": {
    "ar": "بصمة ملف وصف الإصدار غير مطابقة",
    "de": "Prüfwert des Freigabedeskriptors stimmt nicht überein",
    "ku": "Hesaba kontrolê ya danasîna weşanê lihev nayê",
    "ckb": "پەنجەمۆری پەڕگەی وەسفی وەشان ناگونجێت"
  },
  "Invalid release descriptor": {
    "ar": "ملف وصف الإصدار غير صالح",
    "de": "Ungültiger Freigabedeskriptor",
    "ku": "Danasîna weşanê nederbasdar e",
    "ckb": "پەڕگەی وەسفی وەشان نادروستە"
  },
  "Invalid source revision": {
    "ar": "إصدار المصدر غير صالح",
    "de": "Ungültige Quellcoderevision",
    "ku": "Guhertoya çavkaniyê nederbasdar e",
    "ckb": "پێداچوونەوەی سەرچاوە نادروستە"
  },
  "Invalid package manifest": {
    "ar": "سجل الحزمة غير صالح",
    "de": "Ungültiges Paketmanifest",
    "ku": "Manifestoya pakêtê nederbasdar e",
    "ckb": "پەڕگەی پاکێج نادروستە"
  },
  "Invalid package inventory": {
    "ar": "قائمة ملفات الحزمة غير صالحة",
    "de": "Ungültige Paketdateiliste",
    "ku": "Lîsteya pelên pakêtê nederbasdar e",
    "ckb": "لیستی فایلەکانی پاکێج نادروستە"
  },
  "Package inventory mismatch": {
    "ar": "قائمة ملفات الحزمة غير مطابقة",
    "de": "Paketdateiliste stimmt nicht überein",
    "ku": "Lîsteya pelên pakêtê lihev nayê",
    "ckb": "لیستی فایلەکانی پاکێج ناگونجێت"
  },
  "Invalid local pairing page": {
    "ar": "صفحة الاقتران المحلية غير صالحة",
    "de": "Ungültige lokale Kopplungsseite",
    "ku": "Rûpela cotkirina herêmî nederbasdar e",
    "ckb": "پەڕەی جووتکردنی ناوخۆیی نادروستە"
  },
  "Could not open the local pairing page": {
    "ar": "تعذّر فتح صفحة الاقتران المحلية",
    "de": "Lokale Kopplungsseite konnte nicht geöffnet werden",
    "ku": "Rûpela cotkirina herêmî nehat vekirin",
    "ckb": "نەتوانرا پەڕەی جووتکردنی ناوخۆیی بکرێتەوە"
  },
  "Unsafe private directory": {
    "ar": "المجلد الخاص غير آمن",
    "de": "Unsicherer privater Ordner",
    "ku": "Peldanka taybet ne ewle ye",
    "ckb": "بوخچەی تایبەت پارێزراو نییە"
  },
  "Unsafe bootstrap lock": {
    "ar": "قفل مشغّل التهيئة غير آمن",
    "de": "Unsichere Bootstrap-Sperre",
    "ku": "Kilîta destpêkerê ne ewle ye",
    "ckb": "قفڵی دەستپێکەر پارێزراو نییە"
  },
  "Expected regular file": {
    "ar": "يلزم ملف عادي",
    "de": "Reguläre Datei erwartet",
    "ku": "Peleke asayî pêwîst e",
    "ckb": "فایلێکی ئاسایی پێویستە"
  },
  "Invalid release file digest": {
    "ar": "بصمة ملف الإصدار غير صالحة",
    "de": "Ungültiger Prüfwert der Freigabedatei",
    "ku": "Hesaba kontrolê ya pela weşanê nederbasdar e",
    "ckb": "پەنجەمۆری فایلی وەشان نادروستە"
  },
  "Invalid package path": {
    "ar": "مسار الحزمة غير صالح",
    "de": "Ungültiger Paketpfad",
    "ku": "Riya pakêtê nederbasdar e",
    "ckb": "ڕێڕەوی پاکێج نادروستە"
  },
  "Package file digest mismatch": {
    "ar": "بصمة ملف الحزمة غير مطابقة",
    "de": "Prüfwert einer Paketdatei stimmt nicht überein",
    "ku": "Hesaba kontrolê ya pela pakêtê lihev nayê",
    "ckb": "پەنجەمۆری فایلی پاکێج ناگونجێت"
  },
  "Missing required package source": {
    "ar": "ملف مصدر مطلوب للحزمة مفقود",
    "de": "Erforderlicher Paketquellcode fehlt",
    "ku": "Pela çavkaniya pakêtê ya pêwîst tune ye",
    "ckb": "سەرچاوەی پێویستی پاکێج ونە"
  },
  "Background or local-network preparation stopped. No automatic retry.": {
    "ar": "توقّفت تهيئة العمل بالخلفية أو الشبكة المحلية. لا توجد إعادة تلقائية.",
    "de": "Vorbereitung von Hintergrundbetrieb oder lokalem Netzwerk gestoppt. Kein automatischer Neuversuch.",
    "ku": "Amadekirina paşperdeyê an tora herêmî hat rawestandin. Dubarekirina xweber tune ye.",
    "ckb": "ئامادەکردنی پاشبنەما یان تۆڕی ناوخۆیی وەستا. هەوڵدانەوەی خۆکار نییە."
  },
  "Open a-Shell for this installer": {
    "ar": "افتح a-Shell لاستخدام هالمثبّت",
    "de": "a-Shell für diesen Installer öffnen",
    "ku": "Ji bo vî sazkerî a-Shell veke",
    "ckb": "بۆ ئەم دامەزرێنەرە a-Shell بکەرەوە"
  },
  "An explicitly approved attempt identifier is required": {
    "ar": "يلزم معرّف محاولة مصرح بها بشكل صريح",
    "de": "Eine ausdrücklich genehmigte Versuchskennung ist erforderlich",
    "ku": "Nasnameya ceribandineke bi eşkere destûrdayî pêwîst e",
    "ckb": "ناسنامەی هەوڵێکی بە ڕوونی ڕێگەپێدراو پێویستە"
  },
  "Attempt identifier is valid only for an approved pair or install": {
    "ar": "معرّف المحاولة صالح فقط لاقتران أو تثبيت مصرح به",
    "de": "Versuchskennung gilt nur für genehmigte Kopplung oder Installation",
    "ku": "Nasnameya ceribandinê tenê ji bo cotkirin an sazkirina destûrdayî derbasdar e",
    "ckb": "ناسنامەی هەوڵ تەنها بۆ جووتکردن یان دامەزراندنی ڕێگەپێدراو دروستە"
  },
  "Local a-Shell Documents directory unavailable": {
    "ar": "مجلد Documents المحلي لـa-Shell غير متاح",
    "de": "Lokaler Documents-Ordner von a-Shell nicht verfügbar",
    "ku": "Peldanka Documents ya herêmî ya a-Shell tune ye",
    "ckb": "بوخچەی ناوخۆیی Documents ـی a-Shell بەردەست نییە"
  },
  "Another Mirsa installer is active": {
    "ar": "مثبّت مرسى آخر شغّال حالياً",
    "de": "Ein anderer Mirsa-Installer ist aktiv",
    "ku": "Sazkereke din a Mirsa çalak e",
    "ckb": "دامەزرێنەرێکی تری میرسا چالاکە"
  },
  "File exceeds size limit": {
    "ar": "حجم الملف يتجاوز الحد المسموح",
    "de": "Datei überschreitet die Größenbegrenzung",
    "ku": "Pel ji sînorê mezinahiyê derbas dibe",
    "ckb": "فایل لە سنووری قەبارە تێدەپەڕێت"
  },
  "Download did not return a complete file": {
    "ar": "التنزيل لم يُرجع ملفاً كاملاً",
    "de": "Download hat keine vollständige Datei geliefert",
    "ku": "Daxistinê peleke tam neanî",
    "ckb": "داگرتن فایلێکی تەواوی نەگەڕاندەوە"
  },
  "Unexpected download encoding": {
    "ar": "ترميز التنزيل غير متوقع",
    "de": "Unerwartete Download-Kodierung",
    "ku": "Kodkirina daxistinê ne li bendê ye",
    "ckb": "کۆدکردنی داگرتن چاوەڕواننەکراوە"
  },
  "Download exceeds size limit": {
    "ar": "التنزيل يتجاوز حد الحجم المسموح",
    "de": "Download überschreitet die Größenbegrenzung",
    "ku": "Daxistin ji sînorê mezinahiyê derbas dibe",
    "ckb": "داگرتن لە سنووری قەبارە تێدەپەڕێت"
  },
  "Download length mismatch": {
    "ar": "حجم التنزيل غير مطابق",
    "de": "Download-Länge stimmt nicht überein",
    "ku": "Dirêjahiya daxistinê lihev nayê",
    "ckb": "درێژیی داگرتن ناگونجێت"
  },
  "Download digest mismatch": {
    "ar": "بصمة التنزيل غير مطابقة",
    "de": "Download-Prüfwert stimmt nicht überein",
    "ku": "Hesaba kontrolê ya daxistinê lihev nayê",
    "ckb": "پەنجەمۆری داگرتن ناگونجێت"
  },
  "Too many package entries": {
    "ar": "عدد عناصر الحزمة أكبر من المسموح",
    "de": "Zu viele Paketeinträge",
    "ku": "Hêmanên pakêtê pir in",
    "ckb": "دانەکانی پاکێج زۆرتر لە سنوورن"
  },
  "Download deadline exceeded": {
    "ar": "انتهت مهلة التنزيل",
    "de": "Download-Zeitlimit überschritten",
    "ku": "Dema daxistinê qediya",
    "ckb": "کاتی دیاریکراوی داگرتن تێپەڕی"
  },
  "Unsafe package archive": {
    "ar": "أرشيف الحزمة غير آمن",
    "de": "Unsicheres Paketarchiv",
    "ku": "Arşîva pakêtê ne ewle ye",
    "ckb": "ئەرشیفی پاکێج پارێزراو نییە"
  },
  "Invalid local pairing code": {
    "ar": "رمز الاقتران المحلي غير صالح",
    "de": "Ungültiger lokaler Kopplungscode",
    "ku": "Koda cotkirina herêmî nederbasdar e",
    "ckb": "کۆدی جووتکردنی ناوخۆیی نادروستە"
  },
  "Mirsa app": {
    "ar": "تطبيق مرسى",
    "de": "Mirsa-App",
    "ku": "Sepana Mirsa",
    "ckb": "ئەپی میرسا"
  },
  "Installer package": {
    "ar": "حزمة المثبّت",
    "de": "Installer-Paket",
    "ku": "Pakêta sazkerê",
    "ckb": "پاکێجی دامەزرێنەر"
  },
  "Authenticated pairing saved privately. No install was started.": {
    "ar": "تم حفظ الاقتران المتحقّق منه بشكل خاص. لم يبدأ أي تثبيت.",
    "de": "Authentifizierte Kopplung privat gespeichert. Keine Installation gestartet.",
    "ku": "Cotkirina piştrastkirî bi taybetî hat tomarkirin. Tu sazkirin nehat destpêkirin.",
    "ckb": "جووتکردنی پشتڕاستکراو بە تایبەتی هەڵگیرا. هیچ دامەزراندنێک دەستی پێ نەکرد."
  },
  "Finished": {
    "ar": "انتهى",
    "de": "Fertig",
    "ku": "Qediya",
    "ckb": "تەواو بوو"
  },
  "Mirsa a-Shell preparation. Device actions require explicit approval.": {
    "ar": "تهيئة مرسى على a-Shell. إجراءات الجهاز تحتاج موافقة صريحة.",
    "de": "Mirsa-Vorbereitung für a-Shell. Geräteaktionen erfordern ausdrückliche Genehmigung.",
    "ku": "Amadekirina Mirsa ji bo a-Shell. Kiryarên amûrê destûra eşkere dixwazin.",
    "ckb": "ئامادەکردنی میرسا بۆ a-Shell. کردارەکانی ئامێر ڕێگەدانی ڕوونیان دەوێت."
  },
  "a-Shell native Python": {
    "ar": "Python الأصلي في a-Shell",
    "de": "Natives Python in a-Shell",
    "ku": "Python ya xwecihî ya a-Shell",
    "ckb": "Python ـی ڕەسەنی a-Shell"
  },
  "Download and integrity checks finished. No device connection or sign-in.": {
    "ar": "اكتمل التنزيل وفحص السلامة. لا اتصال بالجهاز ولا تسجيل دخول.",
    "de": "Download und Integritätsprüfungen abgeschlossen. Keine Geräteverbindung oder Anmeldung.",
    "ku": "Daxistin û kontrolên yekparebûnê qediyan. Ne girêdana amûrê ne jî têketin hat kirin.",
    "ckb": "داگرتن و پشکنینەکانی یەکپارچەیی تەواو بوون. هیچ پەیوەندییەکی ئامێر یان چوونەژوورەوەیەک نەکرا."
  },
  "Installer stopped safely": {
    "ar": "توقّف المثبّت بأمان",
    "de": "Installer sicher gestoppt",
    "ku": "Sazker bi ewlehî hat rawestandin",
    "ckb": "دامەزرێنەر بە سەلامەتی وەستا"
  },
  "Saved device identity is missing. Explicit re-pairing is required. No automatic retry.": {
    "ar": "هوية الجهاز المحفوظة مفقودة. يلزم إعادة اقتران صريحة. لا توجد إعادة تلقائية.",
    "de": "Gespeicherte Geräteidentität fehlt. Ausdrückliche Neukopplung erforderlich. Kein automatischer Neuversuch.",
    "ku": "Nasnameya amûrê ya tomarkirî tune ye. Cotkirina nû ya eşkere pêwîst e. Dubarekirina xweber tune ye.",
    "ckb": "ناسنامەی هەڵگیراوی ئامێر ونە. جووتکردنەوەی ڕوون پێویستە. هەوڵدانەوەی خۆکار نییە."
  },
  "Stopped. No apps deleted. No automatic retry.": {
    "ar": "توقّفنا. لم يُحذف أي تطبيق. لا توجد إعادة تلقائية.",
    "de": "Gestoppt. Keine Apps gelöscht. Kein automatischer Neuversuch.",
    "ku": "Hat rawestandin. Tu sepan nehat jêbirin. Dubarekirina xweber tune ye.",
    "ckb": "وەستا. هیچ ئەپێک نەسڕایەوە. هەوڵدانەوەی خۆکار نییە."
  },
  "Diagnostic report delivered.": {
    "ar": "تم تسليم تقرير التشخيص.",
    "de": "Diagnosebericht zugestellt.",
    "ku": "Rapora teşxîsê hat gihandin.",
    "ckb": "ڕاپۆرتی دەستنیشانکردن گەیەندرا."
  },
  "Diagnostic report could not be delivered automatically.": {
    "ar": "تعذّر تسليم تقرير التشخيص تلقائياً.",
    "de": "Diagnosebericht konnte nicht automatisch zugestellt werden.",
    "ku": "Rapora teşxîsê bi xweberî nehat gihandin.",
    "ckb": "نەتوانرا ڕاپۆرتی دەستنیشانکردن خۆکارانە بگەیەندرێت."
  },
  "Temporary program cleanup was not completed. Private signing state was kept.": {
    "ar": "لم يكتمل تنظيف ملفات البرنامج المؤقتة. تم الاحتفاظ بحالة التوقيع الخاصة.",
    "de": "Bereinigung temporärer Programmdateien nicht abgeschlossen. Privater Signierstatus wurde beibehalten.",
    "ku": "Paqijkirina pelên demkî yên bernameyê neqediya. Rewşa taybet a îmzekirinê hat parastin.",
    "ckb": "پاککردنەوەی فایلە کاتییەکانی بەرنامە تەواو نەبوو. دۆخی تایبەتی واژۆکردن پارێزرا."
  },
  "Device": {
    "ar": "الجهاز",
    "de": "Gerät",
    "ku": "Amûr",
    "ckb": "ئامێر"
  },
  "main": {
    "ar": "الرئيسي",
    "de": "Haupt-App",
    "ku": "sereke",
    "ckb": "سەرەکی"
  },
  "app": {
    "ar": "التطبيق",
    "de": "App",
    "ku": "sepan",
    "ckb": "ئەپ"
  },
  " or ": {
    "ar": " أو ",
    "de": " oder ",
    "ku": " an ",
    "ckb": " یان "
  },
  ", ": {
    "ar": "، ",
    "de": ", ",
    "ku": ", ",
    "ckb": "، "
  },
  "Install": {
    "ar": "التثبيت",
    "de": "Installieren",
    "ku": "Sazkirin",
    "ckb": "دامەزراندن"
  },
  "Profile ({value0}): checking cached profile, else downloading.": {
    "ar": "ملف التعريف ({value0})، عم نتحقّق من النسخة المحفوظة أو ننزّله.",
    "de": "Profil ({value0}): Gespeichertes Profil prüfen, andernfalls herunterladen.",
    "ku": "Profîl ({value0}): Profîla tomarkirî tê kontrolkirin, yan tê daxistin.",
    "ckb": "پڕۆفایل ({value0})، پڕۆفایلی هەڵگیراو دەپشکنرێت، ئەگەر نەبوو دادەگیرێت."
  },
  "{value0} verified from cache": {
    "ar": "تم التحقّق من {value0} من النسخة المحفوظة",
    "de": "{value0} aus dem Cache geprüft",
    "ku": "{value0} ji depoya demkî hat piştrastkirin",
    "ckb": "{value0} لە هەڵگیراوەکە پشتڕاست کرایەوە"
  },
  "{value0} downloading": {
    "ar": "عم ننزّل {value0}",
    "de": "{value0} wird heruntergeladen",
    "ku": "{value0} tê daxistin",
    "ckb": "{value0} دادەگیرێت"
  },
  "{value0} verified": {
    "ar": "تم التحقّق من {value0}",
    "de": "{value0} geprüft",
    "ku": "{value0} hat piştrastkirin",
    "ckb": "{value0} پشتڕاست کرایەوە"
  },
  "لم يتم التأكيد. لم تُلغَ أي شهادة.": {
    "ar": "لم يتم التأكيد. لم تُلغَ أي شهادة.",
    "de": "Nicht bestätigt. Kein Zertifikat widerrufen.",
    "ku": "Nehat piştrastkirin. Tu sertîfîka nehat betalkirin.",
    "ckb": "پشتڕاست نەکرایەوە. هیچ بڕوانامەیەک هەڵنەوەشایەوە."
  },
  "خطأ أبل 7460: وصلت لحد شهادات التطوير. لا يتم إلغاء أي شهادة تلقائياً.": {
    "ar": "خطأ أبل 7460، وصلت لحد شهادات التطوير. لا يتم إلغاء أي شهادة تلقائياً.",
    "de": "Apple-Fehler 7460: Das Limit für Entwicklungszertifikate ist erreicht. Kein Zertifikat wird automatisch widerrufen.",
    "ku": "Çewtiya Apple 7460: Sînorê sertîfîkayên pêşxistinê hat gihîştin. Tu sertîfîka bi xweberî nayê betalkirin.",
    "ckb": "هەڵەی Apple 7460، گەیشتیتە سنووری بڕوانامەکانی گەشەپێدان. هیچ بڕوانامەیەک خۆکارانە هەڵناوەشێندرێتەوە."
  },
  "إلغاء العملية بدون إلغاء شهادات": {
    "ar": "إلغاء العملية بدون إلغاء شهادات",
    "de": "Ohne Zertifikatswiderruf abbrechen",
    "ku": "Bê betalkirina sertîfîkayan betal bike",
    "ckb": "بەبێ هەڵوەشاندنەوەی بڕوانامەکان هەڵبوەشێنەوە"
  },
  "اختر شهادة واحدة بالاسم والجهاز والرقم التسلسلي الكامل.": {
    "ar": "اختر شهادة واحدة بالاسم والجهاز والرقم التسلسلي الكامل.",
    "de": "Ein Zertifikat anhand von Name, Gerät und vollständiger Seriennummer wählen.",
    "ku": "Sertîfîkayekê li gor nav, amûr û hejmara rêzê ya tam hilbijêre.",
    "ckb": "یەک بڕوانامە بە ناو، ئامێر و ژمارەی زنجیرەیی تەواو هەڵبژێرە."
  },
  "تحذير: التطبيقات الموقعة بالشهادة المختارة قد تتوقف، ومنها مرسى أو SideStore.": {
    "ar": "تحذير، التطبيقات الموقّعة بالشهادة المختارة قد تتوقف، ومنها مرسى أو SideStore.",
    "de": "Warnung: Mit dem gewählten Zertifikat signierte Apps können nicht mehr funktionieren, auch Mirsa oder SideStore.",
    "ku": "Hişyarî: Dibe ku sepanên bi sertîfîkaya hilbijartî îmzekirî nexebitin, di nav de Mirsa an SideStore.",
    "ckb": "ئاگاداری، ئەپە واژۆکراوەکان بە بڕوانامەی هەڵبژێردراو لەوانەیە لە کار بکەون، لەوانە میرسا یان SideStore."
  },
  "عدم الاختيار أو انتهاء المهلة يلغي العملية بدون إلغاء أي شهادة.": {
    "ar": "عدم الاختيار أو انتهاء المهلة يلغي العملية بدون إلغاء أي شهادة.",
    "de": "Ohne Auswahl oder bei Zeitablauf wird ohne Zertifikatswiderruf abgebrochen.",
    "ku": "Bê hilbijartin an bi qedandina demê, bê betalkirina sertîfîkayekê tê rawestandin.",
    "ckb": "هەڵنەبژاردن یان تەواوبوونی کات کردارەکە بەبێ هەڵوەشاندنەوەی هیچ بڕوانامەیەک هەڵدەوەشێنێتەوە."
  },
  "لم يتم الاختيار. لم تُلغَ أي شهادة.": {
    "ar": "لم يتم الاختيار. لم تُلغَ أي شهادة.",
    "de": "Nichts ausgewählt. Kein Zertifikat widerrufen.",
    "ku": "Tiştek nehat hilbijartin. Tu sertîfîka nehat betalkirin.",
    "ckb": "هیچ هەڵنەبژێردرا. هیچ بڕوانامەیەک هەڵنەوەشایەوە."
  },
  "لم يتم تأكيد الإلغاء. لم تُلغَ أي شهادة.": {
    "ar": "لم يتم تأكيد الإلغاء. لم تُلغَ أي شهادة.",
    "de": "Widerruf nicht bestätigt. Kein Zertifikat widerrufen.",
    "ku": "Betalkirin nehat piştrastkirin. Tu sertîfîka nehat betalkirin.",
    "ckb": "هەڵوەشاندنەوە پشتڕاست نەکرایەوە. هیچ بڕوانامەیەک هەڵنەوەشایەوە."
  },
  "تغيرت الشهادة المختارة أو اختفت. توقفت العملية بدون إلغاء.": {
    "ar": "تغيرت الشهادة المختارة أو اختفت. توقّفنا بدون إلغاء.",
    "de": "Das gewählte Zertifikat wurde geändert oder ist verschwunden. Ohne Widerruf gestoppt.",
    "ku": "Sertîfîkaya hilbijartî guherî an winda bû. Bê betalkirinê hat rawestandin.",
    "ckb": "بڕوانامەی هەڵبژێردراو گۆڕا یان ون بوو. بەبێ هەڵوەشاندنەوە وەستا."
  },
  "خطأ أبل 7460: لا يوجد مكان لشهادة جديدة. لن نلغي شيئاً بدون اختيارك وتأكيدك.": {
    "ar": "خطأ أبل 7460، لا يوجد مكان لشهادة جديدة. لن نلغي شيئاً بدون اختيارك وتأكيدك.",
    "de": "Apple-Fehler 7460: Kein Platz für ein neues Zertifikat. Ohne deine Auswahl und Bestätigung wird nichts widerrufen.",
    "ku": "Çewtiya Apple 7460: Ji bo sertîfîkayeke nû cih tune ye. Bê hilbijartin û piştrastkirina te tiştek nayê betalkirin.",
    "ckb": "هەڵەی Apple 7460، شوێن بۆ بڕوانامەی نوێ نییە. بەبێ هەڵبژاردن و پشتڕاستکردنەوەی تۆ هیچ هەڵناوەشێندرێتەوە."
  },
  "سيتم إلغاء الشهادة التي أكّدتها فقط. لا توجد إعادة تلقائية.": {
    "ar": "سيتم إلغاء الشهادة التي أكّدتها فقط. لا توجد إعادة تلقائية.",
    "de": "Nur das von dir bestätigte Zertifikat wird widerrufen. Kein automatischer Neuversuch.",
    "ku": "Tenê sertîfîkaya ku te piştrast kiriye dê were betalkirin. Dubarekirina xweber tune ye.",
    "ckb": "تەنها ئەو بڕوانامەیەی پشتڕاستت کردەوە هەڵدەوەشێندرێتەوە. هەوڵدانەوەی خۆکار نییە."
  },
  "تعذر التحقق من قائمة الشهادات بعد الإلغاء. لا يوجد طلب جديد.": {
    "ar": "تعذّر التحقّق من قائمة الشهادات بعد الإلغاء. لا يوجد طلب جديد.",
    "de": "Zertifikatsliste nach Widerruf nicht prüfbar. Keine neue Anfrage.",
    "ku": "Piştî betalkirinê lîsteya sertîfîkayan nehat piştrastkirin. Daxwaza nû tune ye.",
    "ckb": "نەتوانرا لیستی بڕوانامەکان دوای هەڵوەشاندنەوە پشتڕاست بکرێتەوە. داواکاریی نوێ نییە."
  },
  "لم يتأكد اختفاء الشهادة الملغاة. لا يوجد طلب جديد أو إعادة.": {
    "ar": "لم يتأكد اختفاء الشهادة الملغاة. لا يوجد طلب جديد أو إعادة.",
    "de": "Entfernung des widerrufenen Zertifikats nicht bestätigt. Keine neue Anfrage oder Wiederholung.",
    "ku": "Rakirina sertîfîkaya betalkirî nehat piştrastkirin. Daxwaza nû an dubarekirin tune ye.",
    "ckb": "لابردنی بڕوانامە هەڵوەشاوەکە پشتڕاست نەکرایەوە. داواکاریی نوێ یان هەوڵدانەوە نییە."
  },
  "تم التأكد من إلغاء الشهادة المختارة. طلب شهادة جديدة مرة واحدة فقط.": {
    "ar": "تم التأكد من إلغاء الشهادة المختارة. طلب شهادة جديدة مرة واحدة فقط.",
    "de": "Widerruf des gewählten Zertifikats bestätigt. Ein neues Zertifikat wird genau einmal angefordert.",
    "ku": "Betalkirina sertîfîkaya hilbijartî hat piştrastkirin. Sertîfîkayeke nû tenê carekê tê xwestin.",
    "ckb": "هەڵوەشاندنەوەی بڕوانامەی هەڵبژێردراو پشتڕاست کرایەوە. تەنها یەک جار داوای بڕوانامەی نوێ دەکرێت."
  },
  "إلغاء هالشهادة": {
    "ar": "إلغاء هالشهادة",
    "de": "Dieses Zertifikat widerrufen",
    "ku": "Vê sertîfîkayê betal bike",
    "ckb": "ئەم بڕوانامەیە هەڵبوەشێنەوە"
  },
  "الاسم ": {
    "ar": "الاسم ",
    "de": "Name ",
    "ku": "Nav ",
    "ckb": "ناو "
  },
  " | الإنشاء (X509 = بداية الصلاحية) ": {
    "ar": " | الإنشاء (X509 = بداية الصلاحية) ",
    "de": " | Erstellt (X509 = Gültigkeitsbeginn) ",
    "ku": " | Çêkirin (X509 = destpêka derbasdariyê) ",
    "ckb": " | دروستکراو (X509 = دەستپێکی کارپێکراوی) "
  },
  " | الجهاز ": {
    "ar": " | الجهاز ",
    "de": " | Gerät ",
    "ku": " | Amûr ",
    "ckb": " | ئامێر "
  },
  " | الرقم التسلسلي ": {
    "ar": " | الرقم التسلسلي ",
    "de": " | Seriennummer ",
    "ku": " | Hejmara rêzê ",
    "ckb": " | ژمارەی زنجیرەیی "
  },
  " | الانتهاء ": {
    "ar": " | الانتهاء ",
    "de": " | Ablauf ",
    "ku": " | Dema qedandinê ",
    "ckb": " | بەسەرچوون "
  },
  " | غير قابلة للاختيار: هوية غير مؤكدة": {
    "ar": " | غير قابلة للاختيار، هوية غير مؤكدة",
    "de": " | Nicht auswählbar: unbestätigte Identität",
    "ku": " | Nayê hilbijartin: nasnameya nepiştrastkirî",
    "ckb": " | هەڵنابژێردرێت، ناسنامە پشتڕاست نەکراوەتەوە"
  },
  "تأكيد إلغاء هذه الشهادة فقط\n": {
    "ar": "تأكيد إلغاء هذه الشهادة فقط\n",
    "de": "Widerruf nur dieses Zertifikats bestätigen\n",
    "ku": "Tenê betalkirina vê sertîfîkayê piştrast bike\n",
    "ckb": "هەڵوەشاندنەوەی تەنها ئەم بڕوانامەیە پشتڕاست بکەرەوە\n"
  },
  "\nتحذير: كل تطبيق يستخدم هالشهادة ممكن يتوقف، ومنها مرسى أو SideStore.": {
    "ar": "\nتحذير، كل تطبيق يستخدم هالشهادة ممكن يتوقف، ومنها مرسى أو SideStore.",
    "de": "\nWarnung: Jede App mit diesem Zertifikat kann nicht mehr funktionieren, auch Mirsa oder SideStore.",
    "ku": "\nHişyarî: Her sepaneke ku vê sertîfîkayê bi kar tîne dikare nexebite, di nav de Mirsa an SideStore.",
    "ckb": "\nئاگاداری، هەر ئەپێک ئەم بڕوانامەیە بەکاربهێنێت لەوانەیە لە کار بکەوێت، لەوانە میرسا یان SideStore."
  },
  "\nإذا مو متأكد، اختار إلغاء العملية. ما رح نلغي غير هالشهادة.": {
    "ar": "\nإذا مو متأكد، اختار إلغاء العملية. ما رح نلغي غير هالشهادة.",
    "de": "\nWenn du unsicher bist, brich ab. Nur dieses Zertifikat wird widerrufen.",
    "ku": "\nHeke ne bawer î, betal bike. Tenê ev sertîfîka dê were betalkirin.",
    "ckb": "\nئەگەر دڵنیا نیت، هەڵوەشاندنەوە هەڵبژێرە. تەنها ئەم بڕوانامەیە هەڵدەوەشێندرێتەوە."
  },
  "اضغط الزر مرة وحدة لتفعيل صورة داخل صورة (PiP)، خلي النافذة العائمة مفتوحة، وافتح الإعدادات.": {
    "ar": "اضغط الزر مرة وحدة لتفعيل صورة داخل صورة (PiP)، خلّي النافذة العائمة مفتوحة، وافتح الإعدادات.",
    "de": "Einmal tippen, um Bild-in-Bild (PiP) zu aktivieren. Das schwebende Fenster offen lassen und Einstellungen öffnen.",
    "ku": "Carekê bitikîne da Wêne di Wêneyê de (PiP) çalak bibe, paceya herikbar vekirî bihêle û Mîhengan veke.",
    "ckb": "جارێک دوگمەکە دابگرە بۆ چالاککردنی وێنە لەناو وێنە (PiP)، پەنجەرەی بچووک کراوە بهێڵەوە و ڕێکخستنەکان بکەرەوە."
  },
  "صورة داخل صورة مو متاحة هون. ما رح كمل لأنه بدونها التطبيق ممكن يتوقف بالخلفية.": {
    "ar": "صورة داخل صورة مو متاحة هون. ما رح نكمل لأن التطبيق ممكن يتوقف بالخلفية بدونها.",
    "de": "Bild-in-Bild ist hier nicht verfügbar. Gestoppt, da die App sonst im Hintergrund angehalten werden könnte.",
    "ku": "Wêne di Wêneyê de li vir tune ye. Hat rawestandin ji ber ku bê wê sepan dikare li paşperdeyê were rawestandin.",
    "ckb": "وێنە لەناو وێنە لێرە بەردەست نییە. وەستا چونکە ئەگەرنا ئەپەکە لە پاشبنەمادا ڕادەگیرێت."
  },
  "رفض النظام صورة داخل صورة. اضغط الزر مرة ثانية أو افتح الصفحة من جديد.": {
    "ar": "رفض النظام صورة داخل صورة. اضغط الزر مرة ثانية أو افتح الصفحة من جديد.",
    "de": "Das System hat Bild-in-Bild abgelehnt. Erneut tippen oder die Seite neu öffnen.",
    "ku": "Pergalê Wêne di Wêneyê de red kir. Dîsa bitikîne an rûpelê ji nû ve veke.",
    "ckb": "سیستەم وێنە لەناو وێنەی ڕەت کردەوە. دووبارە دابگرە یان پەڕەکە بکەرەوە."
  },
  "ما انضغط الزر بالوقت المحدد، توقفت قبل أي شي على الجهاز.": {
    "ar": "ما انضغط الزر بالوقت المحدد. توقّفنا قبل أي إجراء على الجهاز.",
    "de": "Die Schaltfläche wurde nicht rechtzeitig gedrückt. Vor jeder Geräteaktion gestoppt.",
    "ku": "Bişkok di dema diyarkirî de nehat tikandin. Berî her kiryara amûrê hat rawestandin.",
    "ckb": "دوگمەکە لە کاتی دیاریکراودا دانەگیرا. پێش هەر کردارێکی ئامێر وەستا."
  },
  "صورة داخل صورة مو شغالة. وقفت قبل أي إجراء على الجهاز.": {
    "ar": "صورة داخل صورة مو شغّالة. توقّفنا قبل أي إجراء على الجهاز.",
    "de": "Bild-in-Bild ist nicht aktiv. Vor jeder Geräteaktion gestoppt.",
    "ku": "Wêne di Wêneyê de ne çalak e. Berî her kiryara amûrê hat rawestandin.",
    "ckb": "وێنە لەناو وێنە چالاک نییە. پێش هەر کردارێکی ئامێر وەستا."
  },
  "الجلسة مسكرة. وقفت قبل أي إجراء على الجهاز.": {
    "ar": "الجلسة مسكّرة. توقّفنا قبل أي إجراء على الجهاز.",
    "de": "Die Sitzung ist geschlossen. Vor jeder Geräteaktion gestoppt.",
    "ku": "Danişîn girtî ye. Berî her kiryara amûrê hat rawestandin.",
    "ckb": "دانیشتنەکە داخراوە. پێش هەر کردارێکی ئامێر وەستا."
  },
  "الإبقاء بالخلفية شغال من قبل.": {
    "ar": "الإبقاء بالخلفية شغّال من قبل.",
    "de": "Hintergrundaktivhaltung ist bereits aktiv.",
    "ku": "Çalakkirina paşperdeyê jixwe çalak e.",
    "ckb": "بەچالاکهێشتنەوەی پاشبنەما پێشتر چالاکە."
  },
  "الإبقاء بالخلفية مو شغال.": {
    "ar": "الإبقاء بالخلفية مو شغّال.",
    "de": "Hintergrundaktivhaltung ist nicht aktiv.",
    "ku": "Çalakkirina paşperdeyê ne çalak e.",
    "ckb": "بەچالاکهێشتنەوەی پاشبنەما چالاک نییە."
  },
  "ما قدرت أشغل الإبقاء بالخلفية (صوت صامت). وقفت قبل أي إجراء على الجهاز.": {
    "ar": "ما قدرنا نشغّل الإبقاء بالخلفية (صوت صامت). توقّفنا قبل أي إجراء على الجهاز.",
    "de": "Hintergrundaktivhaltung mit lautlosem Audio konnte nicht gestartet werden. Vor jeder Geräteaktion gestoppt.",
    "ku": "Çalakkirina paşperdeyê bi dengê bêdeng dest pê nekir. Berî her kiryara amûrê hat rawestandin.",
    "ckb": "نەتوانرا بەچالاکهێشتنەوەی پاشبنەما (دەنگی بێدەنگ) دەست پێ بکات. پێش هەر کردارێکی ئامێر وەستا."
  },
  "إذا طلب a-Shell الوصول للشبكة المحلية اضغط «سماح». إذا ما ظهر الطلب، افتح الإعدادات ثم الخصوصية والأمان ثم الشبكة المحلية وفعّل a-Shell. لازم تكون متصل بالـWi-Fi وLocalDevVPN.": {
    "ar": "إذا طلب إذن الشبكة المحلية.\nاضغط سماح.\nAllow\nإذا ما ظهر الطلب.\nروح على الإعدادات.\nSettings\nبعدين الخصوصية والأمان.\nPrivacy & Security\nبعدين الشبكة المحلية.\nLocal Network\nفعّل هالتطبيق.\na-Shell\nاتصل بالواي فاي.\nتأكّد هالتطبيق شغّال.\nLocalDevVPN",
    "de": "Wenn a-Shell Zugriff auf das lokale Netzwerk anfordert, auf „Erlauben“ tippen. Ohne Nachfrage unter Einstellungen, Datenschutz & Sicherheit, Lokales Netzwerk a-Shell aktivieren. WLAN und LocalDevVPN müssen verbunden sein.",
    "ku": "Heke a-Shell destûra tora herêmî bixwaze, Destûr bide bitikîne. Heke daxwaz xuya nebe, Mîheng, Nepenî û Ewlehî, Tora Herêmî veke û a-Shell çalak bike. Wi-Fi û LocalDevVPN divê girêdayî bin.",
    "ckb": "ئەگەر a-Shell داوای دەستگەیشتن بە تۆڕی ناوخۆیی کرد، ڕێگەدان هەڵبژێرە. ئەگەر داواکارییەک دەرنەکەوت، ڕێکخستنەکان، تایبەتمەندی و ئاسایش، تۆڕی ناوخۆیی بکەرەوە و a-Shell چالاک بکە. Wi-Fi و LocalDevVPN دەبێت پەیوەست بن."
  },
  "تم إرسال طلب الشبكة. ما فينا نقرأ إذن iOS مباشرة، نجاح الإرسال وحده مو تأكيد إن الإذن مفعّل.": {
    "ar": "تم إرسال طلب الشبكة. ما فينا نقرأ إذن iOS مباشرة، نجاح الإرسال وحده مو تأكيد إن الإذن مفعّل.",
    "de": "Netzwerkanfrage gesendet. Die iOS-Berechtigung kann nicht direkt ausgelesen werden; erfolgreiches Senden bestätigt sie nicht.",
    "ku": "Daxwaza torê hat şandin. Em nikarin destûra iOS rasterast bixwînin; şandin bi tenê çalakbûna destûrê piştrast nake.",
    "ckb": "داواکاریی تۆڕ نێردرا. ناتوانین ڕێگەپێدانی iOS ڕاستەوخۆ بخوێنینەوە، تەنها ناردن پشتڕاستی ناکاتەوە کە ڕێگەپێدان چالاکە."
  },
  "الإبقاء بالخلفية شغال بصوت صامت. لا ضمان مطلق، ابقَ قريب من الشاشة.": {
    "ar": "الإبقاء بالخلفية شغّال بصوت صامت. لا ضمان مطلق، ابقَ قريب من الشاشة.",
    "de": "Hintergrundaktivhaltung läuft mit lautlosem Audio. Keine Garantie; bleib in Bildschirmnähe.",
    "ku": "Çalakkirina paşperdeyê bi dengê bêdeng dixebite. Garantî tune ye; nêzî ekranê bimîne.",
    "ckb": "بەچالاکهێشتنەوەی پاشبنەما بە دەنگی بێدەنگ کار دەکات. مسۆگەر نییە، نزیکی شاشەکە بمێنەوە."
  },
  "افتح المثبّت من a-Shell.": {
    "ar": "افتح المثبّت من a-Shell.",
    "de": "Installer in a-Shell öffnen.",
    "ku": "Sazkerê di a-Shell de veke.",
    "ckb": "دامەزرێنەر لە a-Shell بکەرەوە."
  },
  "اتصل بشبكة Wi-Fi، بيانات الهاتف لحالها ما بتكفي للاقتران.": {
    "ar": "اتصل بشبكة Wi-Fi، بيانات الهاتف لحالها ما بتكفي للاقتران.",
    "de": "Mit WLAN verbinden. Mobile Daten allein reichen zur Kopplung nicht aus.",
    "ku": "Bi Wi-Fi ve girêde. Daneyên mobîl bi tenê ji bo cotkirinê ne bes in.",
    "ckb": "بە Wi-Fi پەیوەست بە. تەنها داتای مۆبایل بۆ جووتکردن بەس نییە."
  },
  "خطوة أساسية لظهور Pair with Mirsa، خلّي النافذة العائمة شغّالة وطفّي الـWi-Fi وشغّله، واستنى يرجع يتصل. إذا بيانات الهاتف شغّالة، فعّل وضع الطيران واطفيه بدل هالخطوة، وتأكد رجع اتصال الـWi-Fi وLocalDevVPN. بعدين افتح الإعدادات ثم الخصوصية والأمان ثم وضع المطوّر، واضغط Pair with Mirsa. الكود بيظهر بالنافذة العائمة بعد الضغط، مو قبل.": {
    "ar": "خطوة أساسية لظهور Pair with Mirsa، خلّي النافذة العائمة شغّالة وطفّي الـWi-Fi وشغّله، واستنّى يرجع يتصل. إذا بيانات الهاتف شغّالة، فعّل وضع الطيران واطفيه بدل هالخطوة، وتأكّد رجع اتصال الـWi-Fi وLocalDevVPN. بعدين افتح الإعدادات ثم الخصوصية والأمان ثم وضع المطوّر، واضغط Pair with Mirsa. الكود بيظهر بالنافذة العائمة بعد الضغط، مو قبل.",
    "de": "Damit Pair with Mirsa erscheint, das schwebende Fenster aktiv lassen, WLAN aus- und einschalten und auf die Verbindung warten. Bei aktiven mobilen Daten stattdessen den Flugmodus ein- und ausschalten. WLAN und LocalDevVPN prüfen. Dann Einstellungen, Datenschutz & Sicherheit, Entwicklermodus öffnen und Pair with Mirsa antippen. Der Code erscheint erst danach im schwebenden Fenster.",
    "ku": "Da Pair with Mirsa xuya bibe, paceya herikbar çalak bihêle, Wi-Fi bigire û veke û li benda girêdanê bimîne. Heke daneyên mobîl çalak in, li şûna vê Moda Balafirê çalak û neçalak bike. Girêdana Wi-Fi û LocalDevVPN kontrol bike. Piştre Mîheng, Nepenî û Ewlehî, Moda Pêşdebir veke û Pair with Mirsa bitikîne. Kod piştî tikandinê di paceya herikbar de xuya dibe, ne berî wê.",
    "ckb": "بۆ دەرکەوتنی Pair with Mirsa پەنجەرەی بچووک چالاک بهێڵەوە، Wi-Fi بکوژێنەوە و دایگیرسێنەوە و چاوەڕێی پەیوەستبوونەوە بکە. ئەگەر داتای مۆبایل چالاکە، لە جیاتی ئەوە دۆخی فڕین چالاک و ناچالاک بکە. دڵنیا بە Wi-Fi و LocalDevVPN پەیوەستن. پاشان ڕێکخستنەکان، تایبەتمەندی و ئاسایش، دۆخی گەشەپێدەر بکەرەوە و Pair with Mirsa دابگرە. کۆدەکە دوای داگرتن لە پەنجەرەی بچووک دەردەکەوێت، نەک پێشتر."
  },
  "الوصول للشبكة المحلية مرفوض. إذا طلب a-Shell الوصول للشبكة المحلية اضغط «سماح». إذا ما ظهر الطلب، افتح الإعدادات ثم الخصوصية والأمان ثم الشبكة المحلية وفعّل a-Shell. لازم تكون متصل بالـWi-Fi وLocalDevVPN.": {
    "ar": "الوصول للشبكة المحلية مرفوض. إذا طلب a-Shell الوصول للشبكة المحلية اضغط «سماح». إذا ما ظهر الطلب، افتح الإعدادات ثم الخصوصية والأمان ثم الشبكة المحلية وفعّل هالتطبيق.\na-Shell لازم تكون متصل بالـWi-Fi وLocalDevVPN.",
    "de": "Zugriff auf lokales Netzwerk verweigert. Wenn a-Shell Zugriff auf das lokale Netzwerk anfordert, auf „Erlauben“ tippen. Ohne Nachfrage unter Einstellungen, Datenschutz & Sicherheit, Lokales Netzwerk a-Shell aktivieren. WLAN und LocalDevVPN müssen verbunden sein.",
    "ku": "Destûra tora herêmî hat redkirin. Heke a-Shell destûra tora herêmî bixwaze, Destûr bide bitikîne. Heke daxwaz xuya nebe, Mîheng, Nepenî û Ewlehî, Tora Herêmî veke û a-Shell çalak bike. Wi-Fi û LocalDevVPN divê girêdayî bin.",
    "ckb": "دەستگەیشتن بە تۆڕی ناوخۆیی ڕەت کرایەوە. ئەگەر a-Shell داوای دەستگەیشتن بە تۆڕی ناوخۆیی کرد، ڕێگەدان هەڵبژێرە. ئەگەر داواکارییەک دەرنەکەوت، ڕێکخستنەکان، تایبەتمەندی و ئاسایش، تۆڕی ناوخۆیی بکەرەوە و a-Shell چالاک بکە. Wi-Fi و LocalDevVPN دەبێت پەیوەست بن."
  },
  "ما قدرنا نرسل طلب الشبكة المحلية. إذا طلب a-Shell الوصول للشبكة المحلية اضغط «سماح». إذا ما ظهر الطلب، افتح الإعدادات ثم الخصوصية والأمان ثم الشبكة المحلية وفعّل a-Shell. لازم تكون متصل بالـWi-Fi وLocalDevVPN.": {
    "ar": "ما قدرنا نرسل طلب الشبكة المحلية. إذا طلب a-Shell الوصول للشبكة المحلية اضغط «سماح». إذا ما ظهر الطلب، افتح الإعدادات ثم الخصوصية والأمان ثم الشبكة المحلية وفعّل هالتطبيق.\na-Shell لازم تكون متصل بالـWi-Fi وLocalDevVPN.",
    "de": "Anfrage an das lokale Netzwerk konnte nicht gesendet werden. Wenn a-Shell Zugriff auf das lokale Netzwerk anfordert, auf „Erlauben“ tippen. Ohne Nachfrage unter Einstellungen, Datenschutz & Sicherheit, Lokales Netzwerk a-Shell aktivieren. WLAN und LocalDevVPN müssen verbunden sein.",
    "ku": "Daxwaza tora herêmî nehat şandin. Heke a-Shell destûra tora herêmî bixwaze, Destûr bide bitikîne. Heke daxwaz xuya nebe, Mîheng, Nepenî û Ewlehî, Tora Herêmî veke û a-Shell çalak bike. Wi-Fi û LocalDevVPN divê girêdayî bin.",
    "ckb": "نەتوانرا داواکاریی تۆڕی ناوخۆیی بنێردرێت. ئەگەر a-Shell داوای دەستگەیشتن بە تۆڕی ناوخۆیی کرد، ڕێگەدان هەڵبژێرە. ئەگەر داواکارییەک دەرنەکەوت، ڕێکخستنەکان، تایبەتمەندی و ئاسایش، تۆڕی ناوخۆیی بکەرەوە و a-Shell چالاک بکە. Wi-Fi و LocalDevVPN دەبێت پەیوەست بن."
  },
  "الاسم {value0} | الإنشاء (X509 = بداية الصلاحية) {value1} | الجهاز {value2} | الرقم التسلسلي {value3} | الانتهاء {value4}": {
    "ar": "الاسم {value0} | الإنشاء (X509 = بداية الصلاحية) {value1} | الجهاز {value2} | الرقم التسلسلي {value3} | الانتهاء {value4}",
    "de": "Name {value0} | Erstellt (X509 = Gültigkeitsbeginn) {value1} | Gerät {value2} | Seriennummer {value3} | Ablauf {value4}",
    "ku": "Nav {value0} | Çêkirin (X509 = destpêka derbasdariyê) {value1} | Amûr {value2} | Hejmara rêzê {value3} | Dema qedandinê {value4}",
    "ckb": "ناو {value0} | دروستکراو (X509 = دەستپێکی کارپێکراوی) {value1} | ئامێر {value2} | ژمارەی زنجیرەیی {value3} | بەسەرچوون {value4}"
  },
  "تأكيد إلغاء هذه الشهادة فقط\n{value0}\nتحذير: كل تطبيق يستخدم هالشهادة ممكن يتوقف، ومنها مرسى أو SideStore.\nإذا مو متأكد، اختار إلغاء العملية. ما رح نلغي غير هالشهادة.": {
    "ar": "تأكيد إلغاء هذه الشهادة فقط\n{value0}\nتحذير، كل تطبيق يستخدم هالشهادة ممكن يتوقف، ومنها مرسى أو SideStore.\nإذا مو متأكد، اختار إلغاء العملية. ما رح نلغي غير هالشهادة.",
    "de": "Widerruf nur dieses Zertifikats bestätigen\n{value0}\nWarnung: Jede App mit diesem Zertifikat kann nicht mehr funktionieren, auch Mirsa oder SideStore.\nWenn du unsicher bist, brich ab. Nur dieses Zertifikat wird widerrufen.",
    "ku": "Tenê betalkirina vê sertîfîkayê piştrast bike\n{value0}\nHişyarî: Her sepaneke ku vê sertîfîkayê bi kar tîne dikare nexebite, di nav de Mirsa an SideStore.\nHeke ne bawer î, betal bike. Tenê ev sertîfîka dê were betalkirin.",
    "ckb": "هەڵوەشاندنەوەی تەنها ئەم بڕوانامەیە پشتڕاست بکەرەوە\n{value0}\nئاگاداری، هەر ئەپێک ئەم بڕوانامەیە بەکاربهێنێت لەوانەیە لە کار بکەوێت، لەوانە میرسا یان SideStore.\nئەگەر دڵنیا نیت، هەڵوەشاندنەوە هەڵبژێرە. تەنها ئەم بڕوانامەیە هەڵدەوەشێندرێتەوە."
  }
}''')
BOOTSTRAP_ALIASES = json.loads(r'''{
  "لم يتم التأكيد. لم تُلغَ أي شهادة.": "Not confirmed. No certificate was revoked.",
  "خطأ أبل 7460: وصلت لحد شهادات التطوير. لا يتم إلغاء أي شهادة تلقائياً.": "Apple error 7460: the development certificate limit has been reached. No certificate is revoked automatically.",
  "إلغاء العملية بدون إلغاء شهادات": "Cancel without revoking certificates",
  "اختر شهادة واحدة بالاسم والجهاز والرقم التسلسلي الكامل.": "Choose one certificate by name, device and full serial number.",
  "تحذير: التطبيقات الموقعة بالشهادة المختارة قد تتوقف، ومنها مرسى أو SideStore.": "Warning: apps signed with the selected certificate may stop working, including Mirsa or SideStore.",
  "عدم الاختيار أو انتهاء المهلة يلغي العملية بدون إلغاء أي شهادة.": "No selection or a timeout cancels without revoking any certificate.",
  "لم يتم الاختيار. لم تُلغَ أي شهادة.": "Nothing selected. No certificate was revoked.",
  "لم يتم تأكيد الإلغاء. لم تُلغَ أي شهادة.": "Revocation not confirmed. No certificate was revoked.",
  "تغيرت الشهادة المختارة أو اختفت. توقفت العملية بدون إلغاء.": "The selected certificate changed or disappeared. Stopped without revoking it.",
  "خطأ أبل 7460: لا يوجد مكان لشهادة جديدة. لن نلغي شيئاً بدون اختيارك وتأكيدك.": "Apple error 7460: no room for a new certificate. Nothing will be revoked without your selection and confirmation.",
  "سيتم إلغاء الشهادة التي أكّدتها فقط. لا توجد إعادة تلقائية.": "Only the certificate you confirmed will be revoked. No automatic retry.",
  "تعذر التحقق من قائمة الشهادات بعد الإلغاء. لا يوجد طلب جديد.": "Could not verify the certificate list after revocation. No new request.",
  "لم يتأكد اختفاء الشهادة الملغاة. لا يوجد طلب جديد أو إعادة.": "The revoked certificate's removal was not confirmed. No new request or retry.",
  "تم التأكد من إلغاء الشهادة المختارة. طلب شهادة جديدة مرة واحدة فقط.": "Selected certificate revocation confirmed. Requesting a new certificate exactly once.",
  "إلغاء هالشهادة": "Revoke this certificate",
  "الاسم ": "Name",
  " | الإنشاء (X509 = بداية الصلاحية) ": "Created (X509 = validity start)",
  " | الجهاز ": "Device",
  " | الرقم التسلسلي ": "Serial number",
  " | الانتهاء ": "Expires",
  " | غير قابلة للاختيار: هوية غير مؤكدة": "Not selectable: unverified identity",
  "تأكيد إلغاء هذه الشهادة فقط\n": "Confirm revoking only this certificate",
  "\nتحذير: كل تطبيق يستخدم هالشهادة ممكن يتوقف، ومنها مرسى أو SideStore.": "Warning: every app using this certificate may stop working, including Mirsa or SideStore.",
  "\nإذا مو متأكد، اختار إلغاء العملية. ما رح نلغي غير هالشهادة.": "If you are not sure, choose cancel. Only this certificate will be revoked.",
  "اضغط الزر مرة وحدة لتفعيل صورة داخل صورة (PiP)، خلي النافذة العائمة مفتوحة، وافتح الإعدادات.": "Tap once to enable Picture in Picture (PiP), keep the floating window open, then open Settings.",
  "صورة داخل صورة مو متاحة هون. ما رح كمل لأنه بدونها التطبيق ممكن يتوقف بالخلفية.": "Picture in Picture is unavailable here. Stopped because the app may otherwise be suspended in the background.",
  "رفض النظام صورة داخل صورة. اضغط الزر مرة ثانية أو افتح الصفحة من جديد.": "The system denied Picture in Picture. Tap again or reopen the page.",
  "ما انضغط الزر بالوقت المحدد، توقفت قبل أي شي على الجهاز.": "The button was not tapped in time. Stopped before any device action.",
  "صورة داخل صورة مو شغالة. وقفت قبل أي إجراء على الجهاز.": "Picture in Picture is not active. Stopped before any device action.",
  "الجلسة مسكرة. وقفت قبل أي إجراء على الجهاز.": "The session is closed. Stopped before any device action.",
  "الإبقاء بالخلفية شغال من قبل.": "Background keepalive is already active.",
  "الإبقاء بالخلفية مو شغال.": "Background keepalive is not active.",
  "ما قدرت أشغل الإبقاء بالخلفية (صوت صامت). وقفت قبل أي إجراء على الجهاز.": "Could not start background keepalive (silent audio). Stopped before any device action.",
  "إذا طلب a-Shell الوصول للشبكة المحلية اضغط «سماح». إذا ما ظهر الطلب، افتح الإعدادات ثم الخصوصية والأمان ثم الشبكة المحلية وفعّل a-Shell. لازم تكون متصل بالـWi-Fi وLocalDevVPN.": "If a-Shell requests Local Network access, tap Allow. If no prompt appears, open Settings, Privacy & Security, Local Network and enable a-Shell. Wi-Fi and LocalDevVPN must be connected.",
  "تم إرسال طلب الشبكة. ما فينا نقرأ إذن iOS مباشرة، نجاح الإرسال وحده مو تأكيد إن الإذن مفعّل.": "Network request sent. We cannot read iOS permission directly; sending alone does not confirm permission is enabled.",
  "الإبقاء بالخلفية شغال بصوت صامت. لا ضمان مطلق، ابقَ قريب من الشاشة.": "Background keepalive is running with silent audio. It is not guaranteed; stay near the screen.",
  "افتح المثبّت من a-Shell.": "Open the installer in a-Shell.",
  "اتصل بشبكة Wi-Fi، بيانات الهاتف لحالها ما بتكفي للاقتران.": "Connect to Wi-Fi. Mobile data alone is not enough for pairing.",
  "خطوة أساسية لظهور Pair with Mirsa، خلّي النافذة العائمة شغّالة وطفّي الـWi-Fi وشغّله، واستنى يرجع يتصل. إذا بيانات الهاتف شغّالة، فعّل وضع الطيران واطفيه بدل هالخطوة، وتأكد رجع اتصال الـWi-Fi وLocalDevVPN. بعدين افتح الإعدادات ثم الخصوصية والأمان ثم وضع المطوّر، واضغط Pair with Mirsa. الكود بيظهر بالنافذة العائمة بعد الضغط، مو قبل.": "To make Pair with Mirsa appear, keep the floating window active, turn Wi-Fi off and on, and wait for reconnection. If mobile data is on, toggle Airplane Mode instead. Check Wi-Fi and LocalDevVPN are connected. Then open Settings, Privacy & Security, Developer Mode and tap Pair with Mirsa. The code appears in the floating window after tapping, not before.",
  "الوصول للشبكة المحلية مرفوض. إذا طلب a-Shell الوصول للشبكة المحلية اضغط «سماح». إذا ما ظهر الطلب، افتح الإعدادات ثم الخصوصية والأمان ثم الشبكة المحلية وفعّل a-Shell. لازم تكون متصل بالـWi-Fi وLocalDevVPN.": "Local Network access denied. If a-Shell asks for Local Network access, tap Allow. If no prompt appears, open Settings, Privacy & Security, Local Network and enable a-Shell. Connect Wi-Fi and LocalDevVPN.",
  "ما قدرنا نرسل طلب الشبكة المحلية. إذا طلب a-Shell الوصول للشبكة المحلية اضغط «سماح». إذا ما ظهر الطلب، افتح الإعدادات ثم الخصوصية والأمان ثم الشبكة المحلية وفعّل a-Shell. لازم تكون متصل بالـWi-Fi وLocalDevVPN.": "Could not send the Local Network request. If a-Shell asks for Local Network access, tap Allow. If no prompt appears, open Settings, Privacy & Security, Local Network and enable a-Shell. Connect Wi-Fi and LocalDevVPN.",
  "الاسم {value0} | الإنشاء (X509 = بداية الصلاحية) {value1} | الجهاز {value2} | الرقم التسلسلي {value3} | الانتهاء {value4}": "Name {value0} | Created (X509 = validity start) {value1} | Device {value2} | Serial number {value3} | Expires {value4}",
  "تأكيد إلغاء هذه الشهادة فقط\n{value0}\nتحذير: كل تطبيق يستخدم هالشهادة ممكن يتوقف، ومنها مرسى أو SideStore.\nإذا مو متأكد، اختار إلغاء العملية. ما رح نلغي غير هالشهادة.": "Confirm revoking only this certificate\n{value0}\nWarning: every app using this certificate may stop working, including Mirsa or SideStore.\nIf you are not sure, choose cancel. Only this certificate will be revoked."
}''')


def terminal_language():
    raw = (os.environ.get('MIRSA_LANG') or os.environ.get('LC_ALL') or os.environ.get('LC_MESSAGES') or os.environ.get('LANG', 'en')).lower().replace('_', '-').split('.')[0]
    if raw.startswith(('ckb', 'sor')):
        return 'ckb'
    return raw.split('-')[0]


def terminal_clean(text):
    text = re.sub(r'\x1b(?:\[[0-?]*[ -/]*[@-~]|\](?:(?!\x07|\x1b\\)[\s\S])*(?:\x07|\x1b\\))', '', str(text))
    return ''.join(c for c in text if c in ('\n', '\u200c', '\u200d') or not unicodedata.category(c).startswith('C'))


def terminal_text(text):
    text = terminal_clean(text)
    lang = terminal_language()
    if text in BOOTSTRAP_TRANSLATIONS:
        return BOOTSTRAP_ALIASES.get(text, text) if lang == 'en' else BOOTSTRAP_TRANSLATIONS[text].get(lang, text)
    # Download descriptors are fixed phrases with a sanitized data label.
    if len(text) < 16384:
        for source, entry in BOOTSTRAP_TRANSLATIONS.items():
            if '{value0}' not in source:
                continue
            pattern = re.escape(source).replace(re.escape('{value0}'), '(?P<value0>.{0,4096}?)')
            match = re.fullmatch(pattern, text)
            if match:
                values = {key: terminal_text(value) for key,value in match.groupdict().items()}
                template = BOOTSTRAP_ALIASES.get(source, source) if lang == 'en' else entry.get(lang, source)
                return template.format_map(values)
    if '\n' in text:
        return '\n'.join(terminal_text(part) for part in text.split('\n'))
    return text


def terminal_color():
    return sys.stdout.isatty() and os.environ.get('TERM') != 'dumb' and 'NO_COLOR' not in os.environ


def line(text):
    text = terminal_clean(terminal_text(text))
    color = terminal_color()
    brand = 'مرسى' if terminal_language() == 'ar' else 'MIRSA'
    prefix = ('\033[38;5;141m' + brand + '\033[0m  ') if color else brand + '  '
    # Let a-Shell shape/wrap logical Unicode text; no cursor rewrites here.
    print((prefix + text).encode(getattr(sys.stdout, 'encoding', None) or 'utf-8', errors='replace').decode(getattr(sys.stdout, 'encoding', None) or 'utf-8'), flush=True)


def download_progress(percent):
    # The caller supplies measured Content-Length progress, never a time guess.
    width = max(1, shutil.get_terminal_size(fallback=(39, 24)).columns - 1)
    if not sys.stdout.isatty() or os.environ.get('TERM') == 'dumb':
        print(str(percent) + '%', flush=True)
        return
    suffix = ' %d%%' % percent
    count = max(0, min(24, width - len(suffix)))
    filled = count * percent // 100
    utf = 'utf' in (getattr(sys.stdout, 'encoding', '') or '').lower() and os.environ.get('MIRSA_ASCII') != '1'
    fill, empty = ('█', '░') if utf else ('#', '.')
    body = fill * filled + empty * (count-filled) + suffix
    if len(body) > width:
        body = body[-width:]
    if terminal_color():
        body = '\033[38;5;141m' + body + '\033[0m'
    print('\r' + body, end='', flush=True)


def private_dir(path):
    path = Path(os.path.abspath(path))
    for parent in [*reversed(path.parents), path]:
        if parent.is_symlink():
            raise BootstrapError("Unsafe private directory")
    path.mkdir(parents=True, mode=0o700, exist_ok=True)
    info = path.stat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise BootstrapError("Private directory permissions must be 0700")
    return path


@contextmanager
def locked(root):
    import fcntl
    fd = os.open(root / ".bootstrap-lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077 or info.st_uid != os.getuid():
            raise BootstrapError("Unsafe bootstrap lock")
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise BootstrapError("Another Mirsa installer is active") from None
        yield
    finally:
        os.close(fd)


def digest(path, limit):
    path = Path(path)
    if path.is_symlink():
        raise BootstrapError("Symlink rejected")
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    h = hashlib.sha256()
    size = 0
    with os.fdopen(fd, "rb") as source:
        if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
            raise BootstrapError("Expected regular file")
        for block in iter(lambda: source.read(65536), b""):
            size += len(block)
            if size > limit:
                raise BootstrapError("File exceeds size limit")
            h.update(block)
    return h.hexdigest()


def private_create(path, content):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as out:
        out.write(content)
        out.flush()
        os.fsync(out.fileno())


def safe_remove_tree(root):
    """Local owned extraction directories only; no dir_fd or symlink traversal."""
    root = Path(root)
    if root.is_symlink():
        root.unlink()
        return
    if not root.exists():
        return
    for base, dirs, files in os.walk(root, topdown=False, followlinks=False):
        for name in files:
            (Path(base) / name).unlink()
        for name in dirs:
            path = Path(base) / name
            path.unlink() if path.is_symlink() else path.rmdir()
    root.rmdir()


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def opener():
    return build_opener(ProxyHandler({}), NoRedirect(), HTTPSHandler())


def raw_url(url):
    try:
        u = urlsplit(url)
        parts = u.path.split("/")
        valid = (u.scheme == "https" and u.netloc == "raw.githubusercontent.com"
                 and not u.query and not u.fragment
                 and len(parts) >= 5 and parts[1:3] == ["Alaaaya", "Mirsa-iOS"]
                 and COMMIT.fullmatch(parts[3])
                 and all(p and p not in (".", "..") and re.fullmatch(r"[A-Za-z0-9_.-]+", p)
                         for p in parts[4:]))
    except (TypeError, ValueError):
        valid = False
    if not valid:
        raise BootstrapError("Expected immutable Mirsa download URL")
    return url


def download(url, target, expected, limit, label, http=None, clock=time.monotonic):
    """Exactly one HTTPS GET. No redirects, proxy, mirror or retry."""
    raw_url(url)
    if not isinstance(expected, str) or not HEX.fullmatch(expected):
        raise BootstrapError("Invalid download digest")
    target = Path(target)
    if target.exists():
        if digest(target, limit) == expected:
            line(label + " verified from cache")
            return target
        raise BootstrapError("Cached file does not match pinned digest")
    fd, temporary = tempfile.mkstemp(prefix=".download-", dir=target.parent)
    until = clock() + 180
    h, count, last = hashlib.sha256(), 0, -1
    try:
        req = Request(url, headers={"User-Agent": "Mirsa-aShell-Installer/1", "Accept-Encoding": "identity"})
        with os.fdopen(fd, "wb") as out, (http or opener()).open(req, timeout=30) as response:
            if response.status != 200:
                raise BootstrapError("Download did not return a complete file")
            if response.headers.get("Content-Encoding", "identity") != "identity":
                raise BootstrapError("Unexpected download encoding")
            length = response.headers.get("Content-Length")
            if length is not None and (not length.isdigit() or int(length) > limit):
                raise BootstrapError("Download exceeds size limit")
            total = int(length) if length is not None else None
            line(label + " downloading")
            while True:
                if clock() >= until:
                    raise BootstrapError("Download deadline exceeded")
                block = response.read1(65536)
                if clock() >= until:
                    raise BootstrapError("Download deadline exceeded")
                if not block:
                    break
                count += len(block)
                if count > limit:
                    raise BootstrapError("Download exceeds size limit")
                h.update(block)
                out.write(block)
                if total:
                    percent = min(100, count * 100 // total)
                    if percent // 5 != last:
                        last = percent // 5
                        download_progress(percent)
            if total is not None and count != total:
                raise BootstrapError("Download length mismatch")
            if h.hexdigest() != expected:
                raise BootstrapError("Download digest mismatch")
            out.flush()
            os.fsync(out.fileno())
        os.replace(temporary, target)
        print(flush=True)
        line(label + " verified")
        return target
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def load_release(path, expected):
    if not HEX.fullmatch(expected or "") or digest(path, 16384) != expected:
        raise BootstrapError("Release descriptor digest mismatch")
    value = json.loads(Path(path).read_text())
    fields = {"schema", "source_commit", "package_url", "package_sha256", "ipa_url", "ipa_sha256"}
    if type(value) is not dict or set(value) != fields or type(value["schema"]) is not int or value["schema"] != 1:
        raise BootstrapError("Invalid release descriptor")
    if not COMMIT.fullmatch(value["source_commit"]):
        raise BootstrapError("Invalid source revision")
    for prefix in ("package", "ipa"):
        raw_url(value[prefix + "_url"])
        if not HEX.fullmatch(value[prefix + "_sha256"]):
            raise BootstrapError("Invalid release file digest")
    return value


def verify_manifest(root):
    root = Path(root)
    path = root / "manifest.json"
    if path.is_symlink() or path.stat().st_size > 4 * 1024 * 1024:
        raise BootstrapError("Invalid package manifest")
    content = json.loads(path.read_text())
    entries = content.get("files") if type(content) is dict else None
    if type(entries) is not dict or not entries or len(entries) > 4000:
        raise BootstrapError("Invalid package inventory")
    actual = set()
    for base, dirs, files in os.walk(root, followlinks=False):
        for name in dirs + files:
            candidate = Path(base) / name
            if candidate.is_symlink():
                raise BootstrapError("Symlink in package")
        for name in files:
            rel = (Path(base) / name).relative_to(root).as_posix()
            if "__pycache__" not in PurePosixPath(rel).parts and rel != "manifest.json":
                actual.add(rel)
    if actual != set(entries):
        raise BootstrapError("Package inventory mismatch")
    for name, sha in entries.items():
        parts = PurePosixPath(name)
        if (not name or "\\" in name or parts.is_absolute() or ".." in parts.parts
                or parts.as_posix() != name or not HEX.fullmatch(sha or "")):
            raise BootstrapError("Invalid package path")
        if digest(root / name, MAX_EXPANDED) != sha:
            raise BootstrapError("Package file digest mismatch")
    for required in ("app/run.py", "device_transport/__init__.py"):
        if required not in entries:
            raise BootstrapError("Missing required package source")


def extract(archive, destination):
    """Bounded, duplicate-free, regular-file-only extraction of pinned package."""
    destination = private_dir(destination)
    stage = Path(tempfile.mkdtemp(prefix=".extract-", dir=destination))
    try:
        with zipfile.ZipFile(archive) as z:
            entries = z.infolist()
            if len(entries) > 4000:
                raise BootstrapError("Too many package entries")
            names, total = set(), 0
            for entry in entries:
                name = entry.filename
                parts = PurePosixPath(name)
                kind = stat.S_IFMT(entry.external_attr >> 16)
                total += entry.file_size
                if (not name or "\\" in name or parts.is_absolute() or ".." in parts.parts
                        or parts.as_posix() != name or name.casefold() in names
                        or entry.is_dir() or kind not in (0, stat.S_IFREG)
                        or entry.flag_bits & 1 or total > MAX_EXPANDED):
                    raise BootstrapError("Unsafe package archive")
                names.add(name.casefold())
                target = stage / name
                target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                private_create(target, z.read(entry))
        verify_manifest(stage)
        return stage
    except BaseException:
        safe_remove_tree(stage)
        raise


def report_bootstrap(commit, stage="dependency-preflight", local_class="OSError"):
    """One fixed-schema POST only, no package import or exception-body logging."""
    if not isinstance(commit, str) or not COMMIT.fullmatch(commit):
        return False
    body = json.dumps({"installer_commit": commit, "stage": "launcher",
                       "substage": stage, "local_class": local_class},
                      sort_keys=True, separators=(",", ":")).encode("ascii")
    try:
        req = Request(_DIAG_ENDPOINT, data=body, method="POST",
                      headers={"Content-Type": "application/json", "User-Agent": "Mirsa-Installer-Diagnostic/1"})
        with opener().open(req, timeout=5) as response:
            if response.status != 202 or response.headers.get_content_type() != "application/json":
                return False
            raw = response.read(4097)
        ack = json.loads(raw)
        return (len(raw) <= 4096 and type(ack) is dict
                and set(ack) == {"accepted", "eventId", "replayed"}
                and ack["accepted"] is True and type(ack["replayed"]) is bool
                and ack["eventId"] == "ins_" + hashlib.sha256(body).hexdigest())
    except (Exception, KeyboardInterrupt):
        return False


def dependency_check():
    if sys.version_info < (3, 9):
        raise BootstrapError("Python 3.9 or newer required")
    from cryptography.hazmat.primitives.asymmetric import ed25519, x25519
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
    # Imports only. This is not device pairing or authentication.
    import fcntl
    return ed25519, x25519, ChaCha20Poly1305, fcntl


def launch_pairing_page(session):
    """Exact a-Shell builtin on its main command context, never shell=True."""
    url = session.launch_url()
    # The URL is an ephemeral capability generated by our loopback server.
    # It never appears in terminal output, diagnostics, or exception bodies.
    if not re.fullmatch(r"http://127\.0\.0\.1:[0-9]{1,5}/k/[A-Za-z0-9_-]{24,96}/", url):
        raise BootstrapError("Invalid local pairing page")
    try:
        result = subprocess.run(["internalbrowser", url], stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, timeout=10, check=False)
    except (OSError, subprocess.SubprocessError):
        raise BootstrapError("Could not open the local pairing page") from None
    if result.returncode != 0:
        raise BootstrapError("Could not open the local pairing page")


def run_device_action(args, release, root, cache):
    """Arm keepalive before any pairing, sign-in or device operation."""
    from device_transport.keepalive import BackgroundSession, BackgroundError
    from device_transport.local_network import prepare_local_network, LocalNetworkError
    session = None
    try:
        network = prepare_local_network(on_line=line)
        session = BackgroundSession(mode="pair" if args.pair else "install", on_line=line)
        session.start()
        if args.pair:
            launch_pairing_page(session)
        session.wait_ready()
        session.require_active()
        if args.pair:
            from device_transport import pair
            line("خطوة أساسية لظهور Pair with Mirsa، خلّي النافذة العائمة شغّالة وطفّي الـWi-Fi وشغّله، "
                 "واستنى يرجع يتصل. إذا بيانات الهاتف شغّالة، فعّل وضع الطيران واطفيه بدل هالخطوة، "
                 "وتأكد رجع اتصال الـWi-Fi وLocalDevVPN. "
                 "بعدين افتح الإعدادات ثم الخصوصية والأمان ثم وضع المطوّر، واضغط Pair with Mirsa. "
                 "الكود بيظهر بالنافذة العائمة بعد الضغط، مو قبل.")
            def emit_code(pin):
                if type(pin) is not str or not re.fullmatch(r"[0-9]{6}", pin):
                    raise BootstrapError("Invalid local pairing code")
                session.require_active()
                session.set_pin(pin)
            pair(root, emit_code=emit_code, on_event=lambda kind, value: None,
                 net_info=network, check_active=session.require_active)
            session.pairing_saved()
            line("Authenticated pairing saved privately. No install was started.")
        else:
            from app.run import prepare_device_pairing, run_installer
            # One launcher, no pairing page/second command. Audio keepalive is
            # already active so Settings can be opened during inline pairing.
            prepare_device_pairing(root, background_check=session.require_active, net_info=network)
            ipa = download(release["ipa_url"], cache / (release["ipa_sha256"] + ".ipa"),
                           release["ipa_sha256"], MAX_IPA, "Mirsa app")
            # Keep prompts in the terminal. The install keeper must not open
            # a browser or depend on PiP staying open over those prompts.
            session.require_active()
            run_installer(ipa, root, args.attempt_id, background_check=session.require_active)
            session.set_status("Finished")
        session.finish()
    except (BackgroundError, LocalNetworkError) as exc:
        # These classes have locally defined constant messages, never remote
        # response text, addresses, pairing keys or account information.
        line(exc.user_message)
        raise BootstrapError("Background or local-network preparation stopped. No automatic retry.") from None
    finally:
        if session is not None:
            session.close()


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=terminal_text("Mirsa a-Shell preparation. Device actions require explicit approval."))
    parser.add_argument("--release", required=True, type=Path)
    parser.add_argument("--release-sha256", required=True)
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--prepare", action="store_true")
    action.add_argument("--pair", action="store_true")
    action.add_argument("--install", action="store_true")
    parser.add_argument("--attempt-id")
    return parser.parse_args(argv)


def main(argv=None):
    args = parse_args(argv)
    release = None
    code = None
    action_started = False
    phase = "dependency-preflight"
    try:
        release = load_release(args.release, args.release_sha256)
        if os.environ.get("TERM_PROGRAM") != "a-Shell":
            raise BootstrapError("Open a-Shell for this installer")
        dependency_check()
        if (args.pair or args.install) and not ATTEMPT.fullmatch(args.attempt_id or ""):
            raise BootstrapError("An explicitly approved attempt identifier is required")
        if not (args.pair or args.install) and args.attempt_id:
            raise BootstrapError("Attempt identifier is valid only for an approved pair or install")
        docs = Path.home().resolve(strict=True) / "Documents"
        if docs.is_symlink() or not docs.is_dir():
            raise BootstrapError("Local a-Shell Documents directory unavailable")
        root = private_dir(docs / ".mirsa-ashell-port")
        line("a-Shell native Python")
        with locked(root):
            if args.pair or args.install:
                attempts = private_dir(root / "attempts")
                private_create(attempts / (args.attempt_id + ".bootstrap"),
                               b"Attempt consumed. No automatic retry. Outcome may be unknown.\n")
            cache = private_dir(root / "downloads")
            phase = "payload-download"
            archive = download(release["package_url"], cache / (release["package_sha256"] + ".zip"),
                               release["package_sha256"], MAX_PACKAGE, "Installer package")
            phase = "payload-extraction"
            code = extract(archive, private_dir(root / "runtime"))
            if not args.pair and not args.install:
                line("Download and integrity checks finished. No device connection or sign-in.")
                return 0
            action_started = True
            sys.dont_write_bytecode = True
            sys.path[:0] = [str(code / "app" / "vendor"), str(code / "app"), str(code)]
            os.environ["MIRSA_INSTALLER_COMMIT"] = release["source_commit"]
            phase = "dependency-preflight"
            run_device_action(args, release, root, cache)
            return 0
    except (Exception, KeyboardInterrupt) as exc:
        # Never echo arbitrary exceptions, HTTP bodies, identities or filesystem paths.
        if type(exc).__name__ == "InstallerStopped":
            return 1  # The application already emitted and reported its safe summary once.
        safe = str(exc) if isinstance(exc, BootstrapError) else "Installer stopped safely"
        line("\033[31m" + safe + "\033[0m")
        reason = getattr(exc, "reason", "")
        if reason in ("re-pair-required", "pairing-record-peer-key", "missing-peer-key"):
            line("Saved device identity is missing. Explicit re-pairing is required. No automatic retry.")
        line("Stopped. No apps deleted. No automatic retry.")
        # Preparation errors are reported too, but never invent an acknowledged delivery.
        if release:
            accepted = report_bootstrap(release["source_commit"], phase)
            line("Diagnostic report delivered." if accepted else "Diagnostic report could not be delivered automatically.")
        return 130 if isinstance(exc, KeyboardInterrupt) else 1
    finally:
        if code is not None:
            try:
                safe_remove_tree(code)
            except OSError:
                line("Temporary program cleanup was not completed. Private signing state was kept.")


if __name__ == "__main__":
    raise SystemExit(main())
