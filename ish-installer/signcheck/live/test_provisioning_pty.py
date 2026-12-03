"""Real terminal, auto disclosure, credential form, working 2FA, token and full developer provisioning."""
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
from test_auth_diagnostics import VECTORS

CHILD=r'''
import sys
from unittest.mock import patch
from test_provisioning_flow import ProvisionFlow,StopAfterProvisioning
from test_full_push_flow import FullFlow
import mirsa_tui,run

def audit(event,args):
 if event in ('socket.connect','socket.connect_ex','socket.getaddrinfo','socket.sendto'):
  raise RuntimeError('OFFLINE')
sys.addaudithook(audit)
def credentials():
 with patch('sys.stdout',sys.__stdout__):return mirsa_tui.sign_in()
def code(self,p,raw):
 with patch('sys.stdout',sys.__stdout__):return mirsa_tui.secret_prompt(p)
with patch.object(run,'credential_form',credentials),patch.object(FullFlow,'code_prompt',code):
 error,requests,prompts,validated=ProvisionFlow().flow(sys.argv[1],real_credentials=True)
assert isinstance(error,StopAfterProvisioning)
assert len(validated)==1 and len(prompts)==2
print('FULL-PROVISIONING-MAIN-PTY-OK',flush=True)
'''

class ProvisioningMainPTY(unittest.TestCase):
    def test_disclosure_credentials_2fa_and_full_provisioning_restore_terminal(self):
        root=Path(__file__).resolve().parent;v=VECTORS[0]
        for mode in ('headerless-dict','json','gzip-xml','gzip-binary'):
            master,slave=pty.openpty();proc=None;raw=b''
            try:
                fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH',30,80,0,0))
                before=termios.tcgetattr(slave)
                env=dict(os.environ,TERM='xterm-256color',PROMPT_TOOLKIT_NO_CPR='1',PYTHONPATH=str(root/'vendor')+os.pathsep+str(root),PYTHONDONTWRITEBYTECODE='1')
                proc=subprocess.Popen([sys.executable,'-c',CHILD,mode],stdin=slave,stdout=slave,stderr=slave,env=env)
                deadline=time.monotonic()+25
                def wait_for(needle):
                    nonlocal raw
                    while needle not in raw:
                        self.assertLess(time.monotonic(),deadline,raw.decode(errors='replace'))
                        if select.select([master],[],[],.05)[0]:raw+=os.read(master,65536)
                        self.assertIsNone(proc.poll(),raw.decode(errors='replace'))
                # Zero keystrokes before real credentials form. No consent Enter.
                wait_for(b'Apple ID')
                self.assertNotIn(b'Press Enter',raw)
                os.write(master,(v['email']+'\t'+v['password']+'\t\r').encode())
                wait_for(b'Verification code')
                select.select([master],[],[],.1);self.assertIsNone(proc.poll())
                os.write(master,b'123456\t')
                fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH',18,45,0,0));proc.send_signal(signal.SIGWINCH)
                os.write(master,b'\r')
                while proc.poll() is None:
                    self.assertLess(time.monotonic(),deadline,raw.decode(errors='replace'))
                    if select.select([master],[],[],.05)[0]:raw+=os.read(master,65536)
                while select.select([master],[],[],0)[0]:raw+=os.read(master,65536)
                self.assertEqual(proc.returncode,0,raw.decode(errors='replace'))
                self.assertIn(b'FULL-PROVISIONING-MAIN-PTY-OK',raw)
                self.assertNotIn(v['password'].encode(),raw)
                self.assertNotIn(b'123456',raw)
                self.assertNotIn(b'SYNTHETIC-TOKEN',raw)
                self.assertIn(b'\x1b[?1049l',raw)
                self.assertEqual(before[:6],termios.tcgetattr(slave)[:6])
                self.assertFalse(any('\u0600'<=c<='\u06ff' for c in raw.decode()))
            finally:
                if proc and proc.poll() is None:proc.kill();proc.wait()
                os.close(master);os.close(slave)

if __name__=='__main__':unittest.main()
