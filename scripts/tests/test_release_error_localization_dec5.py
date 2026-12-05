#!/usr/bin/env python3
"""Source guards + Python fixtures for the Swift regex contract, NOT an iOS runtime test."""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
EDITOR = (ROOT / 'ios-app/Apps/IPAEditorService.swift').read_text()
DECRYPT = (ROOT / 'ios-app/AppStore/FairPlayDecryptor.swift').read_text()
APPS = (ROOT / 'ios-app/Apps/EncryptedApps.swift').read_text()
LANGUAGES = ('english', 'arabic', 'german', 'kurmanji', 'sorani')
PATTERN = re.search(r'let pattern = #"(.*?)"#', EDITOR).group(1)
REGEX = re.compile(PATTERN, re.I)


def sizes(message):
    # Mirrors the bounded regex contract, not Swift execution.
    if len(message.encode('utf-16-le')) // 2 > 512:
        return None
    m = REGEX.fullmatch(message)
    return (m[1], m[2] or m[3]) if m else None


class ReleaseErrorLocalization(unittest.TestCase):
    def test_both_error_surfaces_use_formatter_before_fallback(self):
        for function, end in [('editingError', '/// Extract only'), ('archiveError', '/// Lists injection')]:
            body = EDITOR.split('static func ' + function, 1)[1].split(end, 1)[0]
            self.assertIn('limitError(detail, language: language)', body)
            if function == 'editingError':
                self.assertLess(body.index('limitError('), body.index('return detail'))
        self.assertNotIn('if lower.hasPrefix("limit exceeded:") { return detail }', EDITOR)

    def test_formatter_is_bounded_and_five_language(self):
        body = EDITOR.split('static func limitError', 1)[1].split('/// No raw symbol', 1)[0]
        self.assertIn('detail.utf16.count <= 512', body)
        self.assertIn('NSRegularExpression', body)
        self.assertNotIn('return detail', body)
        for lang in LANGUAGES:
            self.assertEqual(body.count('case .' + lang + ':'), 2)
        self.assertEqual(body.count(r'\(actual)'), 5)
        self.assertEqual(body.count(r'\(limit)'), 5)

    def test_actual_rust_limit_format_fixtures(self):
        fixtures = [
            ("archive entry 'Payload/App.app/file' is 512.1 MiB (limit 512.0 MiB)", '512.1 MiB', '512.0 MiB'),
            ('archive total 16.1 GiB is over the 16.0 GiB limit', '16.1 GiB', '16.0 GiB'),
            ('app Info.plist is 4.1 MiB (limit 4.0 MiB)', '4.1 MiB', '4.0 MiB'),
            ('app executable is 1.6 GiB (limit 1.5 GiB)', '1.6 GiB', '1.5 GiB'),
            ('Debian package file is 129.0 MiB (limit 128.0 MiB)', '129.0 MiB', '128.0 MiB'),
            ('compressed Debian payload is 129.0 MiB (limit 128 MiB)', '129.0 MiB', '128 MiB'),
            ("package entry 'lib/foo.dylib' is 257.0 MiB (limit 256.0 MiB)", '257.0 MiB', '256.0 MiB'),
            ('package total 4.6 GiB is over the 4.0 GiB limit', '4.6 GiB', '4.0 GiB'),
            ('Mach-O file is 1.6 GiB (limit 1.5 GiB)', '1.6 GiB', '1.5 GiB'),
            ('framework Info.plist is 4.1 MiB (limit 4 MiB)', '4.1 MiB', '4 MiB'),
            ('injected code is 256.1 MiB (limit 256 MiB)', '256.1 MiB', '256 MiB'),
            ('library is 513 B (limit 512 B)', '513 B', '512 B'),
            ("file 'suspicious 99 GiB name' is 5.0 MiB (limit 4.0 MiB)", '5.0 MiB', '4.0 MiB'),
            ('tree total 4.6 GiB is over the 4.0 GiB limit', '4.6 GiB', '4.0 GiB'),
            ("package file 'test' is 5.0 MiB (limit 4.0 MiB)", '5.0 MiB', '4.0 MiB'),
        ]
        for suffix, actual, limit in fixtures:
            with self.subTest(suffix=suffix):
                self.assertEqual(sizes('Limit exceeded: ' + suffix), (actual, limit))

    def test_all_current_rust_size_limit_templates(self):
        templates = []
        for name in ('ipa_editor.rs', 'tweak_targets.rs'):
            source = (ROOT / 'rust-core/src' / name).read_text()
            templates += re.findall(r'format!\("(Limit exceeded: [^"\n]+)"', source)
        self.assertTrue(templates)
        for template in templates:
            # Expand Rust format placeholders, without executing any Rust/archive input.
            sample = template.replace('{}', '4.6 GiB')
            sample = re.sub(r'\{[^{}]+\}', 'sample.dylib', sample)
            with self.subTest(template=template):
                self.assertIsNotNone(sizes(sample))

    def test_malformed_or_untrusted_data_never_extracts_prose(self):
        for text in ('Limit exceeded: unsupported format /private/file',
                     'Limit exceeded: file is 5.0 MiB (limit 4 MiB) trailing data',
                     'Limit exceeded: file\nis 5.0 MiB (limit 4 MiB)',
                     'Limit exceeded: file is -5 MiB (limit 4 MiB)',
                     'Limit exceeded: file is 5 MB (limit 4 MiB)',
                     'Limit exceeded: ' + 'x' * 513 + ' is 5 MiB (limit 4 MiB)'):
            self.assertIsNone(sizes(text))

    def test_typed_decrypt_reasons_have_five_languages(self):
        expected = ('cannotListExtractedFiles', 'oversizedArchive', 'tooManyEntries', 'missingOutput')
        description = DECRYPT.split('var errorDescription:', 1)[1]
        for name in expected:
            self.assertIn('case ' + name, DECRYPT)
            body = re.split(r'\n            case ', description.split('case .' + name, 1)[1], maxsplit=1)[0]
            self.assertIn('return tr5(', body)
            for label in ('de:', 'ckb:', 'kmr:'):
                self.assertIn(label, body)
        self.assertIn('Error.oversizedArchive(total: total, limit: maxTotalUncompressed)', DECRYPT)
        self.assertIn('Error.tooManyEntries(count: files.count, limit: maxEntries)', DECRYPT)
        self.assertIn('Int64(clamping: total)', DECRYPT)
        self.assertIn('Int64(clamping: limit)', DECRYPT)
        for raw in ('cannot list extracted files', 'too many files in IPA', 'IPA too large: total'):
            self.assertNotIn('Error.ioError("' + raw, DECRYPT)

    def test_missing_paths_diagnostic_only_and_existing_os_details_kept(self):
        self.assertEqual(APPS.count('throw FairPlayDecryptor.Error.missingOutput(path:'), 2)
        self.assertNotIn('Error.ioError("Decrypted IPA missing at', APPS)
        body = DECRYPT.split('case .missingOutput:', 1)[1].split('case .ioError', 1)[0]
        self.assertNotIn(r'\(path)', body)
        self.assertIn('failure.diagnosticDetail', APPS)
        self.assertIn('NSLog("%@", detail)', APPS)
        self.assertIn('throw Error.ioError(error.localizedDescription)', DECRYPT)
        self.assertIn('case .ioError(let detail):', DECRYPT)
        self.assertIn(r'Decryption failed: \(detail)', DECRYPT)


if __name__ == '__main__':
    unittest.main()
