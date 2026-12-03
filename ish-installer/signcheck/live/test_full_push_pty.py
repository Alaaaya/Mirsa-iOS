"""Actual installed main through SRP and HTTP to physical PTY code entry."""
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

CHILD=r'''
import sys
from unittest.mock import patch
from test_full_push_flow import FullFlow,StopAfterLogin
import mirsa_tui

def audit(event,args):
 if event in ('socket.connect','socket.connect_ex','socket.getaddrinfo','socket.sendto','urllib.Request'):
  # urllib.Request is production request construction only, not network.
  if event!='urllib.Request':raise RuntimeError('OFFLINE')
sys.addaudithook(audit)
class Case(FullFlow):
 def code_prompt(self,p,raw):
  with patch('sys.stdout',sys.__stdout__):return mirsa_tui.secret_prompt(p)
body=b'' if sys.argv[1]=='empty' else b'<ui>'+b' '*65536+b'</ui>'
c=Case()
error,screens,requests,raw=c.flow(body)
assert isinstance(error,StopAfterLogin)
assert len(screens)==2 and screens[1].kind=='code'
print('FULL-MAIN-PTY-OK',flush=True)
'''

class FullMainPTY(unittest.TestCase):
    def test_main_http200_empty_and_large_bodies_wait_for_code_and_restore_terminal(self):
        root=Path(__file__).resolve().parent
        for mode in ('empty','large'):
            master,slave=pty.openpty();proc=None;raw=b''
            try:
                fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH',30,80,0,0))
                before=termios.tcgetattr(slave)
                env=dict(os.environ,TERM='xterm-256color',PROMPT_TOOLKIT_NO_CPR='1',PYTHONPATH=str(root/'vendor')+os.pathsep+str(root),PYTHONDONTWRITEBYTECODE='1')
                proc=subprocess.Popen([sys.executable,'-c',CHILD,mode],stdin=slave,stdout=slave,stderr=slave,env=env)
                deadline=time.monotonic()+15
                while b'Verification code' not in raw:
                    self.assertLess(time.monotonic(),deadline,raw.decode(errors='replace'))
                    if select.select([master],[],[],.05)[0]:raw+=os.read(master,65536)
                    self.assertIsNone(proc.poll(),raw.decode(errors='replace'))
                # No Enter or synthetic code has been sent. It must remain in
                # code entry, with push already accepted, not auto-exit.
                select.select([master],[],[],.1)
                self.assertIsNone(proc.poll())
                os.write(master,b'123456\t')
                fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH',16,40,0,0));proc.send_signal(signal.SIGWINCH)
                os.write(master,b'\r')
                while proc.poll() is None:
                    self.assertLess(time.monotonic(),deadline,raw.decode(errors='replace'))
                    if select.select([master],[],[],.05)[0]:raw+=os.read(master,65536)
                while select.select([master],[],[],0)[0]:raw+=os.read(master,65536)
                self.assertEqual(proc.returncode,0,raw.decode(errors='replace'))
                self.assertIn(b'FULL-MAIN-PTY-OK',raw)
                self.assertNotIn(b'123456',raw)
                self.assertIn(b'\x1b[?1049l',raw)
                self.assertEqual(before[:6],termios.tcgetattr(slave)[:6])
                self.assertFalse(any('\u0600'<=c<='\u06ff' for c in raw.decode()))
            finally:
                if proc and proc.poll() is None:proc.kill();proc.wait()
                os.close(master);os.close(slave)

if __name__=='__main__':unittest.main()
