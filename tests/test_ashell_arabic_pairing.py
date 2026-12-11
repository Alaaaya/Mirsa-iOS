"""Offline Arabic copy and retained local-only PIN banner regressions."""
import io
import json
import os
from pathlib import Path
import re
import sys
import unittest
from unittest.mock import patch
ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'ashell-port-installer/app'
sys.path[:0] = [str(APP), str(APP/'vendor')]
import mirsa_progress as ui
import terminal_locale as locale

class ArabicPairingTests(unittest.TestCase):
    def setUp(self):
        self.env = patch.dict(os.environ, {'MIRSA_LANG': 'ar'})
        self.env.start()
        self.addCleanup(self.env.stop)

    def board(self, width=39, height=24, mode='256'):
        return ui.Dashboard(out=io.StringIO(), size=lambda: os.terminal_size((width,height)), mode=mode, unicode=True, clock=lambda:10)

    def test_pairing_label_exact_arabic(self):
        self.assertEqual(locale.tr('Pairing code'), 'رمز الاقتران')

    def test_banner_has_six_big_digits_and_full_spaced_code(self):
        pin='802349'
        for width in (30,39,47,65,90):
            for mode in ('256','true','16','mono',None):
                board=self.board(width,mode=mode)
                board.pairing_code(pin)
                rows=board.pairing_rows()
                self.assertEqual(len(rows),9)
                text='\n'.join(rows)
                self.assertIn('رمز الاقتران',text)
                self.assertIn('8 0 2 3 4 9',text)
                for row in range(5):
                    self.assertIn(' '.join(ui.PIN_DIGITS[d][row] for d in pin),rows[row+2])
                for row in rows:self.assertLessEqual(ui.visible_width(row),width-1)
                if mode in ('mono',None):self.assertNotIn('\x1b',text)
                else:self.assertIn('\x1b',text)

    def test_pin_retained_on_every_redraw_until_explicit_completion(self):
        board=self.board()
        board.begin('device')
        board.pairing_code('802349')
        for draw in (lambda:board.draw(force=True),lambda:board.note('local'),lambda:board.progress(.5,'local'),lambda:board.above('Settings')):
            board.out.seek(0);board.out.truncate(0)
            draw()
            # progress is rate-limited, but the source block remains retained.
            self.assertIn('8 0 2 3 4 9','\n'.join(board.pairing_rows()))
        self.assertNotIn('802349',str([(s.note,s.details,s.info,s.suffix) for s in board.steps]))
        board.out.seek(0);board.out.truncate(0)
        board.pairing_code(None)
        self.assertIsNone(board._pairing_pin)
        self.assertEqual(board.pairing_rows(),[])
        self.assertNotIn('8 0 2 3 4 9',board.out.getvalue())
        self.assertIn('\x1b[J',board.out.getvalue())

    def test_close_clears_pin_even_on_failure(self):
        board=self.board();board.pairing_code('802349');board.close()
        self.assertIsNone(board._pairing_pin)
        self.assertEqual(board.pairing_rows(),[])

    def test_narrow_phone_still_has_complete_spaced_code(self):
        for width in (17,24,30):
            board=self.board(width)
            board.pairing_code('000019')
            self.assertIn('0 0 0 0 1 9','\n'.join(board.pairing_rows()))
            for row in board.pairing_rows():self.assertLessEqual(ui.visible_width(row),width-1)

    def test_small_height_keeps_pin_visible(self):
        board=self.board(height=16)
        board.pairing_code('802349')
        text=board.out.getvalue()
        self.assertIn('رمز الاقتران',text)
        self.assertIn('8 0 2 3 4 9',text)
        self.assertLessEqual(board.drawn,14)

    def test_invalid_pin_never_enters_output(self):
        for pin in ('12345','1234567','1234\n5','PRIVATE_PIN','١٢٣٤٥٦',None,123456):
            with self.assertRaises(ValueError):ui.pairing_block(pin)

    def test_plain_banner_preserves_ascii_glyph_spacing(self):
        out=io.StringIO()
        with patch.object(ui.shutil,'get_terminal_size',return_value=os.terminal_size((39,24))):ui.show_pairing_code('802349',out=out)
        for row in ui.pairing_block('802349',38):self.assertIn(row,out.getvalue())
        self.assertNotIn('\x1b',out.getvalue())

    def test_arabic_instructions_short_separate_lines_with_exact_apple_labels(self):
        key='Open Settings, Privacy & Security, Developer Mode, then Pair with Mirsa. Accept Trust if iOS asks. If Pair with Mirsa is missing, turn Wi-Fi off and on, reconnect, and check LocalDevVPN.'
        text=locale.tr(key)
        for label in ('الإعدادات','الخصوصية والأمان','وضع المطوّر','Settings','Privacy & Security','Developer Mode','Pair with Mirsa'):self.assertIn(label,text)
        for row in text.splitlines():
            self.assertLessEqual(ui.visible_width(row),38)
            self.assertNotRegex(row,r'[\u202a-\u202e\u2066-\u2069]')
        self.assertEqual(locale.tr('Verification code (6 digits)'), 'كود التحقّق، ست أرقام')

    def test_arabic_diagnostic_labels_keep_machine_payload_separate(self):
        summary='stage=anisette-provisioning HTTP=503 endpoint=ani.sidestore.io'
        shown=ui.diagnostic_text(summary)
        self.assertIn('تجهيز خدمة تسجيل الدخول',shown)
        self.assertIn('رمز الخطأ',shown)
        self.assertIn('ani.sidestore.io',shown)
        self.assertNotIn('stage=',shown)
        self.assertEqual(summary,'stage=anisette-provisioning HTTP=503 endpoint=ani.sidestore.io')

    def test_arabic_time_units(self):
        self.assertIn('ث',ui.duration(3))
        self.assertIn('د',ui.duration(63))
        self.assertIn('س',ui.duration(3603))

if __name__=='__main__':unittest.main()
