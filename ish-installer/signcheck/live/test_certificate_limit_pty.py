"""Full main, real credential/2FA/certificate forms in a real terminal."""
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

CHILD=r"""
import sys
from unittest.mock import patch
import test_provisioning_flow as f
from test_full_push_flow import FullFlow
import mirsa_tui,run
from mirsa_ashell.errors import BoundaryError

def audit(event,args):
 if event in ('socket.connect','socket.connect_ex','socket.getaddrinfo','socket.sendto'):
  raise RuntimeError('OFFLINE')
sys.addaudithook(audit)
def credentials():
 with patch('sys.stdout',sys.__stdout__):return mirsa_tui.sign_in()
def code(self,p,raw):
 with patch('sys.stdout',sys.__stdout__):return mirsa_tui.secret_prompt(p)
answers=[]
def choose(p):
 with patch('sys.stdout',sys.__stdout__):
  try:
   result=mirsa_tui.text_prompt(p)
  except KeyboardInterrupt:
   answers.append('cancel');return 'cancel'
 answers.append(result);return result
# Harness choice callback delegates to the real terminal form, not canned answers.
class ActualChoices:
 def __iter__(self):return self
 def __next__(self):
  raise AssertionError('The real form is invoked by capture wrapper')
original=f.patch.object
def patched(obj,name,value,*a,**kw):
 if obj is run and name=='choice_prompt':value=choose
 return original(obj,name,value,*a,**kw)
with patch.object(run,'credential_form',credentials),patch.object(FullFlow,'code_prompt',code):
 with patch.object(f.patch,'object',patched):
  error,requests,prompts,validated=f.ProvisionFlow().flow('gzip-binary',real_credentials=True,certificate_case='quota')
revokes=sum('revokeDevelopmentCert' in r.full_url for r in requests)
csrs=sum('submitDevelopmentCSR' in r.full_url for r in requests)
if sys.argv[1]=='yes':
 assert isinstance(error,f.StopAfterProvisioning) and len(validated)==1 and revokes==1 and csrs==2
else:
 assert isinstance(error,BoundaryError) and revokes==0 and csrs==1
print('CERTIFICATE-MAIN-PTY-OK',flush=True)
"""

class CertificateMainPTY(unittest.TestCase):
    def test_real_default_decline_explicit_confirm_cancel_and_resize(self):
        root=Path(__file__).resolve().parent;v=VECTORS[0]
        for mode in ('default','decline','yes','cancel'):
            master,slave=pty.openpty();proc=None;raw=b''
            try:
                fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH',35,100,0,0))
                before=termios.tcgetattr(slave)
                env=dict(os.environ,TERM='xterm-256color',PROMPT_TOOLKIT_NO_CPR='1',PYTHONPATH=str(root/'vendor')+os.pathsep+str(root),PYTHONDONTWRITEBYTECODE='1')
                proc=subprocess.Popen([sys.executable,'-c',CHILD,mode],stdin=slave,stdout=slave,stderr=slave,env=env)
                deadline=time.monotonic()+30
                def wait_for(needle):
                    nonlocal raw
                    while needle not in raw:
                        self.assertLess(time.monotonic(),deadline,raw.decode(errors='replace'))
                        if select.select([master],[],[],.05)[0]:raw+=os.read(master,65536)
                        self.assertIsNone(proc.poll(),raw.decode(errors='replace'))
                wait_for(b'Apple ID')
                os.write(master,(v['email']+'\t'+v['password']+'\t\r').encode())
                wait_for(b'Verification code')
                os.write(master,b'123456\t\r')
                wait_for(b'Certificate limit reached')
                if mode=='cancel':os.write(master,b'\x03')
                elif mode=='default':os.write(master,b'\r')
                else:
                    os.write(master,b'\t\t\r')
                    wait_for(b'FINAL CONFIRMATION')
                    fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH',20,55,0,0));proc.send_signal(signal.SIGWINCH)
                    os.write(master,b'\t\r' if mode=='yes' else b'\r')
                while proc.poll() is None:
                    self.assertLess(time.monotonic(),deadline,raw.decode(errors='replace'))
                    if select.select([master],[],[],.05)[0]:raw+=os.read(master,65536)
                while select.select([master],[],[],0)[0]:raw+=os.read(master,65536)
                self.assertEqual(proc.returncode,0,raw.decode(errors='replace'))
                self.assertIn(b'CERTIFICATE-MAIN-PTY-OK',raw)
                self.assertNotIn(v['password'].encode(),raw);self.assertNotIn(b'123456',raw)
                self.assertNotIn(b'SYNTHETIC-TOKEN',raw)
                self.assertEqual(before[:6],termios.tcgetattr(slave)[:6])
            finally:
                if proc and proc.poll() is None:proc.kill();proc.wait()
                os.close(master);os.close(slave)
