"""Real Linux PTY raw-mode restoration and resize, no device or account calls."""
import fcntl
import os
from pathlib import Path
import pty
import select
import signal
import struct
import subprocess
import sys
import termios
import time
import unittest

CHILD = r'''
import asyncio,sys
from mirsa_tui import Form, Prompt, choice_form, code_form
# Seal network in child too. Only terminal I/O is allowed here.
def audit(event,args):
 if event in ('socket.connect','socket.connect_ex','socket.getaddrinfo','socket.gethostbyname','socket.gethostbyaddr','socket.sendto'):
  raise RuntimeError('OFFLINE')
sys.addaudithook(audit)
f=Form('Mirsa · تسجيل الدخول','synthetic terminal only',[('Apple ID',False),('كلمة السر',True)],'تسجيل الدخول')
mode=sys.argv[1]
if mode.startswith('choice'):
 f=choice_form(Prompt('اختار طريقة التحقق',kind='choice',options=(('ابعتلي إشعار',''),('ابعتلي SMS','2'),('عندي رمز','1'))))
elif mode.startswith('code'):
 f=code_form(Prompt('Code requested',sms_fallback=True))
elif mode.startswith('resend'):
 f=code_form(Prompt('SMS requested',options=(('Resend SMS','2'),('Switch to push','push'))))
elif mode.startswith('confirm'):
 f=choice_form(Prompt('Request another code?',kind='choice',options=(('Back to code','back'),('Confirm SMS','send'))))
if mode=='error':
 f.app.pre_run_callables.append(lambda: asyncio.get_running_loop().call_later(.1,lambda:f.app.exit(exception=RuntimeError('synthetic'))))
try:
 v=f.run()
 assert v==({'choice_push':'','choice_sms':'2','choice_existing':'1','code_ok':('987654',),'code_sms':'2','resend_sms':'2','resend_push':'push','confirm_back':'back','confirm_send':'send'}.get(mode,('a@b.invalid','HIDDEN123')))
 print('FORM-OK',flush=True)
except KeyboardInterrupt:
 assert mode in ('cancel','code_cancel')
 print('FORM-CANCEL',flush=True)
except RuntimeError:
 assert sys.argv[1]=='error'
 print('FORM-ERROR',flush=True)
assert all(not b.text and not b._undo_stack for b in f.buffers)
'''

class Tests(unittest.TestCase):
    def check(self, mode):
        master,slave=pty.openpty();proc=None;raw=b''
        try:
            fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH',28,74,0,0))
            before=termios.tcgetattr(slave)
            root=Path(__file__).resolve().parent
            env=dict(os.environ,TERM='xterm-256color',PROMPT_TOOLKIT_NO_CPR='1',PYTHONPATH=str(root/'vendor')+os.pathsep+str(root),PYTHONDONTWRITEBYTECODE='1')
            proc=subprocess.Popen([sys.executable,'-c',CHILD,mode],stdin=slave,stdout=slave,stderr=slave,env=env)
            deadline=time.monotonic()+8
            # Do not send secrets until raw mode and hidden-password renderer exist.
            while b'\x1b[?1049h' not in raw:
                self.assertLess(time.monotonic(),deadline,'PTY initialization timeout')
                if select.select([master],[],[],.1)[0]:raw+=os.read(master,65536)
                self.assertIsNone(proc.poll(),'child exited before raw mode')
            if mode!='error':
                data={'choice_push':b'', 'choice_sms':b'\t', 'choice_existing':b'\x1b[B\x1b[B',
                      'code_ok':b'987654\t', 'code_sms':b'987654\t\t', 'code_cancel':b'987654','resend_sms':b'987654\t\t','resend_push':b'987654\t\t\t','confirm_back':b'','confirm_send':b'\t'}.get(mode,b'a@b.invalid\tHIDDEN123')
                os.write(master,data)
                fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH',14,27,0,0));proc.send_signal(signal.SIGWINCH)
                os.write(master,b'\x03' if mode in ('cancel','code_cancel') else b'\r' if mode.startswith(('choice','code','resend','confirm')) else b'\t\r')
            while proc.poll() is None:
                self.assertLess(time.monotonic(),deadline,'PTY completion timeout')
                if select.select([master],[],[],.1)[0]:raw+=os.read(master,65536)
            while select.select([master],[],[],0)[0]:raw+=os.read(master,65536)
            self.assertEqual(proc.returncode,0,raw.decode(errors='replace'))
            self.assertNotIn(b'HIDDEN123',raw);self.assertNotIn(b'987654',raw)
            self.assertIn(('FORM-'+('ERROR' if mode=='error' else 'CANCEL' if mode in ('cancel','code_cancel') else 'OK')).encode(),raw)
            self.assertIn(b'\x1b[?1049l',raw)
            self.assertIn(b'\x1b[?25h',raw)
            after=termios.tcgetattr(slave)
            self.assertEqual(after[:6],before[:6])
            # musl's NCCS=32 includes padding beyond Linux's 19 c_cc slots.
            # CPython 3.9 exposes uninitialized padding. Check every actual
            # named control character, not those nondeterministic tail bytes.
            names=('VINTR','VQUIT','VERASE','VKILL','VEOF','VTIME','VMIN',
                   'VSWTC','VSTART','VSTOP','VSUSP','VEOL','VREPRINT',
                   'VDISCARD','VWERASE','VLNEXT','VEOL2')
            for name in names:
                if hasattr(termios,name):
                    index=getattr(termios,name)
                    self.assertEqual(after[6][index],before[6][index],name)
        finally:
            if proc and proc.poll() is None:proc.kill();proc.wait()
            os.close(master);os.close(slave)
    def test_real_pty_three_choices_navigation(self):
        for mode in ('choice_push','choice_sms','choice_existing'):self.check(mode)
    def test_real_pty_code_masking_resize_and_fallback(self):
        for mode in ('code_ok','code_sms','code_cancel'):self.check(mode)
    def test_real_pty_resend_switch_and_cancel_first_confirmation(self):
        for mode in ('resend_sms','resend_push','confirm_back','confirm_send'):self.check(mode)
    def test_real_pty_success_resize_and_raw_mode_restore(self):self.check('ok')
    def test_real_pty_ctrl_c_and_raw_mode_restore(self):self.check('cancel')
    def test_real_pty_exception_and_raw_mode_restore(self):self.check('error')

if __name__=='__main__':unittest.main()
