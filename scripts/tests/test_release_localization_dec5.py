"""Source/resource release guards. Device execution and language review remain separate."""
import collections
import json
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
LANGUAGES = ("en", "ar", "de", "ckb", "kmr")
STRING = r'"(?:[^"\\]|\\.)*"'

def table(path):
    result = {}
    for key, value in re.findall(r'(' + STRING + r')\s*=\s*(' + STRING + r')\s*;', path.read_text()):
        key, value = json.loads(key), json.loads(value)
        if key in result:
            raise AssertionError(f"duplicate resource key {key!r} in {path}")
        if not value.strip() or "\ufffd" in value:
            raise AssertionError(f"invalid value {key!r} in {path}")
        result[key] = value
    return result

class ReleaseLocalizationTests(unittest.TestCase):
    def test_no_duplicate_localization_dictionary_keys(self):
        source = (ROOT / "ios-app/Apps/MirsaTr.swift").read_text()
        for name in ("deByEnglish", "ckb", "kmr", "ckbKeys", "kmrKeys"):
            body = source.split(f"static let {name}: [String: String] = [", 1)[1].split("\\n    ]", 1)[0]
            keys = re.findall(r'^\\s*(' + STRING + r')\\s*:', body, re.M)
            duplicates = [k for k, n in collections.Counter(keys).items() if n > 1]
            self.assertEqual(duplicates, [], f"Duplicate {name} keys crash at initialization")

    def test_shortcuts_metadata_in_all_five_languages(self):
        source = (ROOT / "ios-app/Apps/AppsIntents.swift").read_text()
        extra = (ROOT / "ios-app/Apps/AppsExtras.swift").read_text().split("struct InstallFromLinkIntent:", 1)[1]
        literals = set()
        for pattern in (
            r'static var title: LocalizedStringResource[^\n]*?(' + STRING + r')',
            r'IntentDescription\((' + STRING + r')',
            r'@Parameter\(title:\s*(' + STRING + r')',
            r'shortTitle:\s*(' + STRING + r')',
            r'TypeDisplayRepresentation\s*=\s*(' + STRING + r')',
        ):
            literals.update(json.loads(s) for s in re.findall(pattern, source + "\n" + extra))
        self.assertGreater(len(literals), 15)
        base = None
        for lang in LANGUAGES:
            values = table(ROOT / f"ios-app/{lang}.lproj/Localizable.strings")
            self.assertFalse(literals - values.keys(), (lang, literals - values.keys()))
            if base is None: base = values.keys()
            self.assertEqual(base, values.keys())

    def test_siri_phrases_preserve_application_name(self):
        source = (ROOT / "ios-app/Apps/AppsIntents.swift").read_text()
        phrases = {
            json.loads(s.replace(r"\(.applicationName)", "${applicationName}"))
            for s in re.findall(STRING, source) if r"\(.applicationName)" in s
        }
        self.assertGreater(len(phrases), 10)
        for lang in LANGUAGES:
            values = table(ROOT / f"ios-app/{lang}.lproj/AppShortcuts.strings")
            self.assertEqual(phrases, values.keys(), lang)
            for phrase in values.values():
                self.assertEqual(phrase.count("${applicationName}"), 1, (lang, phrase))

    def test_kurdish_renewal_summaries_preserve_format(self):
        source = (ROOT / "ios-app/Apps/MirsaTr.swift").read_text()
        for name in ("ckbKeys", "kmrKeys"):
            body = source.split(f"static let {name}: [String: String] = [", 1)[1].split("\n    ]", 1)[0]
            match = re.search(r'"refresh.report.ok":\s*(' + STRING + r')', body)
            self.assertIsNotNone(match, name)
            self.assertEqual(json.loads(match[1]).count("%d"), 2)
            self.assertIn('"refresh.failedGeneric":', body)

    def test_settings_does_not_promise_background_self_renewal(self):
        source = (ROOT / "ios-app/Apps/AppsView.swift").read_text()
        self.assertNotIn("without opening Mirsa", source)
        self.assertNotIn("بلا ما تفتح مرسى", source)
        self.assertIn("Mirsa must open and stay in the foreground", source)

if __name__ == "__main__":
    unittest.main()
