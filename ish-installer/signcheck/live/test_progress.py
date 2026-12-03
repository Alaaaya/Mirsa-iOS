"""Plain Arabic log rendering, width, native output and real PTY coverage."""
import io
import os
import re
import sys
import fcntl
import pty
import select
import struct
import subprocess
import termios
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
from wcwidth import wcswidth
from mirsa_progress import lines, progress, _visual
import run

class Progress(unittest.TestCase):
    def test_arabic_and_latin_values_are_separate_and_not_midword_wrapped(self):
        source='الجهاز  iPhone Alaa\nإصدار النظام  27.0.1\nعم أفحص الاقتران الآمن قبل تسجيل الدخول'
        for width in (80,40,20,12,5,2,1):
            with self.subTest(width=width):
                rendered=lines(source,width)
                self.assertTrue(rendered)
                for line in rendered:
                    self.assertLessEqual(wcswidth(line),max(1,width-1))
                    self.assertFalse(re.search('[A-Za-z0-9]',line) and re.search('[\ufe70-\ufeff\u0600-\u06ff]',line),line)
        self.assertEqual(lines('الجهازiPhone Alaa',80),[_visual('الجهاز'),'iPhone Alaa'])
        self.assertEqual(lines('الجهاز  iPhone Alaa',80),[_visual('الجهاز'),'iPhone Alaa'])
        self.assertEqual(lines('عم أفحص الاقتران الآمن',12),[_visual('عم أفحص'),_visual('الاقتران'),_visual('الآمن')])

    def test_display_cells_not_python_length_and_no_control_injection(self):
        for width in (2,5,8,12):
            for line in lines('界界界界 e\u0301e\u0301e\u0301 مرحبا\x1b[31m بالجميع\r\u202e',width):
                self.assertLessEqual(wcswidth(line),max(1,width-1));self.assertNotIn('\x1b',line);self.assertNotIn('\r',line);self.assertNotIn('\u202e',line)
        self.assertEqual(lines('e\u0301e\u0301e\u0301',4),['e\u0301e\u0301e\u0301'])

    def test_resize_is_read_for_each_progress_and_long_words_elide_not_wrap(self):
        out=io.StringIO()
        with patch('mirsa_progress.shutil.get_terminal_size',side_effect=[os.terminal_size((80,24)),os.terminal_size((9,24))]) as size:
            progress('الجهاز',file=out);progress('iPhoneLongDeviceIdentifier',file=out)
        self.assertEqual(size.call_count,2)
        self.assertEqual(out.getvalue().splitlines()[0],_visual('الجهاز'))
        self.assertEqual(len(out.getvalue().splitlines()),2)
        self.assertTrue(out.getvalue().splitlines()[1].endswith('…'))
        self.assertLessEqual(wcswidth(out.getvalue().splitlines()[1]),8)

    def test_tui_rendering_remains_separate_no_double_bidi(self):
        from mirsa_tui import rtl
        self.assertEqual(lines('الجهاز',80),[rtl('الجهاز')])
        self.assertNotIn('mirsa_progress',Path(run.ROOT/'mirsa_tui.py').read_text())

    def test_native_output_has_separate_device_values_and_no_raw_errors(self):
        out=io.StringIO();native='نجح الاتصال بالآيفون نفسه عبر القناة المشفّرة.\nالجهاز  iPhone Alaa\nالموديل  iPhone16,2\nإصدار النظام  27.0.1\nRAW-SECRET-TOKEN\n'
        with patch.object(run.subprocess,'run',return_value=SimpleNamespace(stdout=native,stderr='SECRET-PASSWORD')) as child,patch('sys.stdout',out):
            run.device_command(['fixed-helper','--test-info','private-path'])
        child.assert_called_once();self.assertTrue(child.call_args.kwargs['check'])
        self.assertEqual(child.call_args.args[0],['fixed-helper','--test-info','private-path'])
        self.assertNotIn('SECRET',out.getvalue());self.assertIn('\niPhone Alaa\n',out.getvalue())
        self.assertIn('\n27.0.1\n',out.getvalue());self.assertNotIn('الجهاز  iPhone',out.getvalue())
        with patch.object(run.subprocess,'run',side_effect=subprocess.CalledProcessError(1,['fixed-helper'],output='SECRET',stderr='SECRET')),patch('sys.stdout',out),self.assertRaises(subprocess.CalledProcessError):
            run.device_command(['fixed-helper'])
        self.assertNotIn('SECRET',out.getvalue())

    def test_real_pty_progress_and_native_log_narrow_and_resize(self):
        root=Path(__file__).resolve().parent
        code=r'''
import os,sys,termios,fcntl,struct
from types import SimpleNamespace
from unittest.mock import patch
from mirsa_progress import progress
import run

def audit(event,args):
 if event in ('socket.connect','socket.connect_ex','socket.getaddrinfo','socket.sendto','urllib.Request'):
  raise RuntimeError('OFFLINE')
sys.addaudithook(audit)
for width in (24,12,5):
 fcntl.ioctl(1,termios.TIOCSWINSZ,struct.pack('HHHH',20,width,0,0))
 print('BEGIN'+str(width),flush=True)
 progress('عم أفحص الاقتران الآمن قبل تسجيل الدخول')
 with patch.object(run.subprocess,'run',return_value=SimpleNamespace(stdout='الجهاز  iPhone Alaa\nإصدار النظام  27.0.1\nSECRET-TOKEN',stderr='SECRET')):
  run.device_command(['fixture'])
 print('END',flush=True)
'''
        master,slave=pty.openpty();proc=None;raw=b''
        try:
            before=termios.tcgetattr(slave)
            env=dict(os.environ,PYTHONPATH=str(root/'vendor')+os.pathsep+str(root),PYTHONDONTWRITEBYTECODE='1')
            proc=subprocess.Popen([sys.executable,'-c',code],stdin=slave,stdout=slave,stderr=slave,env=env)
            proc.wait(timeout=15)
            while select.select([master],[],[],.05)[0]:raw+=os.read(master,65536)
            self.assertEqual(proc.returncode,0,raw.decode(errors='replace'));self.assertNotIn(b'SECRET',raw)
            self.assertNotIn(b'\x1b',raw)
            width=None
            for line in raw.decode().splitlines():
                if line.startswith('BEGIN'):width=int(line[5:]);continue
                if line=='END':width=None;continue
                if width is not None:
                    self.assertLessEqual(wcswidth(line),width-1,line)
                    self.assertFalse(re.search('[A-Za-z0-9]',line) and re.search('[\ufe70-\ufeff\u0600-\u06ff]',line),line)
            self.assertEqual(before[:6],termios.tcgetattr(slave)[:6])
        finally:
            if proc and proc.poll() is None:proc.kill();proc.wait()
            os.close(master);os.close(slave)

if __name__=='__main__':unittest.main()
