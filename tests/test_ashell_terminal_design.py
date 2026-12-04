"""Offline renderer coverage. No transport, account, device or network calls."""
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
APP = Path(os.environ.get('MIRSA_TERMINAL_TEST_APP', ROOT/'ashell-port-installer/app'))
sys.path[:0] = [str(APP), str(APP/'vendor')]
import mirsa_progress as ui
import terminal_locale as locale

class Terminal(io.StringIO):
    encoding = 'utf-8'
    def isatty(self):
        return True

class TerminalDesignTests(unittest.TestCase):
    def board(self, width=39, lang='en', mode='256', unicode=True):
        with patch.dict(os.environ, {'MIRSA_LANG':lang}):
            return ui.Dashboard(out=io.StringIO() if mode is None else Terminal(), size=lambda:os.terminal_size((width,80)), mode=mode, unicode=unicode, clock=lambda:10)

    def test_widths_all_languages_states_modes(self):
        for lang in locale.SUPPORTED:
            for width in (2,5,12,17,18,24,30,39,47,65,90):
                for mode in ('256','true','16','mono',None):
                    for unicode in (True,False):
                        b=self.board(width,lang,mode,unicode)
                        for i,s in enumerate(b.steps):
                            s.state=('done','pending','current','warn','failed','skipped')[i%6]
                            s.started=1
                            s.ended=2
                            s.fraction=.68
                            s.note='safe \x1b[2Jtext\r\x00\u202eevil'
                            s.details=['x'*100]
                        for line in b.logo()+b.box():
                            self.assertLessEqual(ui.visible_width(line),width-1,(lang,width,mode,repr(line)))
                            self.assertNotIn('\x1b[2J',line)
                            self.assertNotIn('\u202e',line)
                            if mode in (None,'mono'):
                                self.assertNotIn('\x1b',line)

    def test_no_time_or_estimated_percentage(self):
        b=self.board()
        b.begin('signing')
        self.assertNotIn('%','\n'.join(b.box()))
        b.progress(.68,estimated=True)
        self.assertNotIn('%','\n'.join(b.box()))
        b.progress(.68,estimated=False)
        self.assertIn('68%','\n'.join(b.box()))
        b.end('signing','failed')
        self.assertNotIn('100%','\n'.join(b.box()))

    def test_mode_detection_and_plain_output(self):
        self.assertIsNone(ui.color_mode(io.StringIO(),{'TERM':'xterm-256color'}))
        t=Terminal()
        for env,want in (({'NO_COLOR':'','TERM':'xterm'},'mono'),({'TERM':'dumb'},None),({'COLORTERM':'truecolor'},'true'),({'TERM':'xterm-256color'},'256')):
            self.assertEqual(ui.color_mode(t,env),want)
        b=self.board(mode=None)
        b.draw();b.draw(force=True)
        self.assertNotIn('\x1b',b.out.getvalue())

    def test_sanitize_all_terminal_controls_and_bidi(self):
        bad='ok\x1b[31mRED\x1b[0m\x1b]0;title\x07\r\b\x00\x85\u202e\u2066SAFE'
        cleaned=ui._clean(bad)
        self.assertNotIn('\x1b',cleaned)
        self.assertNotIn('\u202e',cleaned)
        self.assertNotIn('\r',cleaned)
        b=self.board()
        b.begin('device',bad)
        b.set_suffix('device',bad)
        b.progress(.1,bad)
        self.assertNotIn('\x1b]','\n'.join(b.box()))

    def test_language_selection(self):
        for value,want in [('ar_DE.UTF-8','ar'),('de-DE','de'),('ku_TR','ku'),('ckb-IQ','ckb'),('fr_FR','en')]:
            self.assertEqual(locale.language({'LANG':value}),want)

    def test_translations_have_four_targets(self):
        for source,entry in locale.CATALOGUE.items():
            self.assertEqual(set(entry),{'ar','de','ku','ckb'},source)
            self.assertTrue(all(isinstance(v,str) and v for v in entry.values()))

    def test_templates_metadata_and_captions_keep_data(self):
        source='الاسم My Cert | الإنشاء (X509 = بداية الصلاحية) 2026 | الجهاز My Phone | الرقم التسلسلي ABC123 | الانتهاء 2027'
        for lang in locale.SUPPORTED:
            result=locale.tr(source,lang)
            for value in ('My Cert','2026','My Phone','ABC123','2027'):
                self.assertIn(value,result)
            self.assertIn('68%',locale.tr('Upload: 68% (chunk 1/2, 4.0 of 6.0 MB).',lang))
            self.assertEqual(locale.tr('unknown remote: foo@example.test',lang),'unknown remote: foo@example.test')
        self.assertTrue(locale.tr(source,'en').startswith('Name My Cert'))
        for source,row in locale.CATALOGUE.items():
            for text in row.values():
                self.assertNotIn('\x1b',text)
                self.assertFalse(any(c in text for c in ('\u202e','\u202d','\u2066','\u2067','\u2068','\u2069')))

    def test_certificate_wrappers_and_opaque_names(self):
        metadata='الاسم Certificate | الإنشاء (X509 = بداية الصلاحية) 2026 | الجهاز Device | الرقم التسلسلي ABC123 | الانتهاء 2027'
        for lang in locale.SUPPORTED:
            label=locale.tr('1) '+metadata,lang)
            self.assertTrue(label.startswith('1) '))
            self.assertIn('Certificate',label)
            self.assertIn('Device',label)
            ineligible=locale.tr(metadata+' | غير قابلة للاختيار: هوية غير مؤكدة',lang)
            self.assertTrue(ineligible.endswith(locale.tr(' | غير قابلة للاختيار: هوية غير مؤكدة',lang).strip()) or ineligible.endswith(locale.tr(' | غير قابلة للاختيار: هوية غير مؤكدة',lang)))
            for value in ('Certificate','Device','ABC123','2027'):
                self.assertIn(value,ineligible)
            self.assertIn('(Certificate)',locale.tr('bundle 1/2 (Certificate)',lang))
            self.assertIn('Device',locale.tr('signing Device',lang))
            self.assertIn('Device',locale.tr('Signing: signing Device (4s elapsed).',lang))
            self.assertIn('(Certificate)',locale.tr('Signing: bundle 1/2 (Certificate) (4s elapsed).',lang))
            if lang!='ar':
                self.assertNotIn('غير قابلة للاختيار',ineligible)
                self.assertNotIn('الاسم',label)

    def test_osc_st_bel_and_unclosed_preserve_disclosures(self):
        import importlib.util
        spec=importlib.util.spec_from_file_location('terminal_bootstrap_review',ROOT/'ashell-port-installer/bootstrap.py')
        bootstrap=importlib.util.module_from_spec(spec);spec.loader.exec_module(bootstrap)
        for clean in (ui._clean,bootstrap.terminal_clean):
            for osc in ('\x1b]0;title\x07','\x1b]0;title\x1b\\'):
                self.assertEqual(clean('Name'+osc+' Serial ABC123 WARNING'),'Name Serial ABC123 WARNING')
            self.assertIn('WARNING',clean('Name\x1b]unclosed Serial ABC123 WARNING'))
            self.assertNotIn('\x1b',clean('Name\x1b]unclosed Serial ABC123 WARNING'))

    def test_actual_sorani_warning_joiners_survive_both_cleaners(self):
        import importlib.util
        spec=importlib.util.spec_from_file_location('joiner_bootstrap',ROOT/'ashell-port-installer/bootstrap.py')
        bootstrap=importlib.util.module_from_spec(spec);spec.loader.exec_module(bootstrap)
        warnings=[row['ckb'] for row in locale.CATALOGUE.values() if '\u200c' in row.get('ckb','')]
        self.assertEqual(len(warnings),5)
        for text in warnings:
            for clean in (ui._clean,bootstrap.terminal_clean):
                self.assertEqual(clean(text),text)
                self.assertEqual(clean(text+'\u200d'),text+'\u200d')
                for control in ('\u202e','\u2066','\u200b','\x00','\x07'):
                    self.assertEqual(clean(text+control),text)
        self.assertEqual(locale.tr('Fast. Private. Yours.','ar'),'سريع. خاص. إلك.')

    def test_legacy_encoding_no_crash(self):
        class ASCII(Terminal):
            encoding='ascii'
            def write(self,text):
                text.encode('ascii')
                return super().write(text)
        with patch.dict(os.environ, {'MIRSA_LANG':'ar'}):
            b=ui.Dashboard(out=ASCII(), size=lambda:os.terminal_size((39,80)))
            b.start();b.begin('upload');b.above('Certificate');b.close()
        self.assertEqual(ui.safe_output('مرسى',ASCII()),'????')

    def test_prompt_values_and_handlers_preserved(self):
        from mirsa_tui import Prompt, choice_form, code_form
        from prompt_toolkit.input import create_pipe_input
        from prompt_toolkit.output import DummyOutput
        with create_pipe_input() as inp:
            with patch.dict(os.environ,{'MIRSA_LANG':'ar'}):
                f=choice_form(Prompt('Choose verification method',kind='choice',options=(('Cancel',''),('Confirm','safe'))), input=inp,output=DummyOutput())
                self.assertEqual(list(f.action_controls.values()),['','safe'])
                self.assertNotEqual(f.app.color_depth, 'invalid')
                inp.send_text('\x1b[B\r')
                self.assertEqual(f.run(),'safe')
            f=code_form(Prompt('Code'),input=inp,output=DummyOutput())
            self.assertFalse(f.validator(('١٢٣٤٥٦',)))
            self.assertTrue(f.validator(('123456',)))
            inp.send_text('123456\t\r')
            self.assertEqual(f.run(),('123456',))
            self.assertTrue(all(not b.text for b in f.buffers))

if __name__=='__main__':
    unittest.main()
