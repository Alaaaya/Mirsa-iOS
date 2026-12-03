"""Exercise the actual CLI diagnostic handler on a real PTY, never network/device."""
import fcntl,os,pty,select,struct,subprocess,sys,termios,time,unittest
from pathlib import Path
CHILD=r'''
import contextlib,plistlib,runpy,socket,subprocess,sys,tempfile
from pathlib import Path
from unittest.mock import patch
from mirsa_ashell import anisette,grandslam
from test_install_integrity import metadata,TEST_TEAM
mode=sys.argv[1];root=Path.cwd();calls=[]
def audit(event,args):
 if event in ('socket.connect','socket.connect_ex','socket.getaddrinfo','socket.sendto','urllib.Request'):
  raise RuntimeError('OFFLINE')
sys.addaudithook(audit)
def forbidden(*a,**kw):raise AssertionError('PRIVATE-NO-ACCOUNT')
def catalog():calls.append('public-catalog');raise RuntimeError('PRIVATE-CATALOG')
def helper(args,**kw):
 assert args[1]=='--mirsa-update-info';calls.append('lookup')
 # Model one waiting discovery helper that succeeds after VPN becomes available.
 # No retry and no attribution of a physical VPN root cause.
 if mode=='native-preflight':raise subprocess.CalledProcessError(1,args,stderr='MIRSA_INSTALL_V1 substage=install-preflight class=IsolationError protocol=none\nMIRSA_PREFLIGHT_V1 reason=plugins-dictionary component=main team=valid\nPRIVATE-DEVICE-TEAM-EXTENSION')
 if mode=='lookup-failure':raise subprocess.CalledProcessError(1,args,stderr='MIRSA_INSTALL_V1 substage=install-preflight class=OperationError protocol=none\nPRIVATE-DEVICE')
 value=metadata()
 if mode=='missing-entitlements':del value['apps']['com.alaa.mirsa']['Entitlements']
 if mode=='late-vpn-empty':value['apps']={};value['catalog_complete']=False
 if mode=='team-missing':del value['apps']['com.alaa.mirsa']['Entitlements']['com.apple.developer.team-identifier']
 if mode=='team-list':value['apps']['com.alaa.mirsa']['Entitlements']['com.apple.developer.team-identifier']=['PRIVATE-TOKEN']
 if mode=='team-different':value['apps']['com.alaa.mirsa']['Entitlements']['com.apple.developer.team-identifier']='B2C3D4E5F6'
 if mode=='team-meta-different':value['apps']['com.alaa.mirsa']['TeamIdentifier']='Z9Y8X7W6V5'
 if mode=='team-meta-bool':value['apps']['com.alaa.mirsa']['TeamIdentifier']=True
 if mode=='team-malicious':value['apps']['com.alaa.mirsa']['Entitlements']['com.apple.developer.team-identifier']='\u202ePRIVATE-\\x1b<script>'
 raw=b'PRIVATE-BROKEN-PLIST'if mode=='malformed-snapshot'else plistlib.dumps(value)
 Path(args[2]).write_bytes(raw)
 return subprocess.CompletedProcess(args,0,stdout='Device information read. No installation performed.\n')
with tempfile.TemporaryDirectory()as tmp,contextlib.ExitStack()as stack:
 for item in (patch.object(Path,'home',lambda:Path(tmp)),patch.object(subprocess,'run',helper),patch.object(anisette,'servers',catalog),patch.object(anisette.RemoteV3AnisetteProvider,'__init__',forbidden),patch.object(grandslam.GrandSlam,'__init__',forbidden),patch.object(grandslam.AppleAccount,'__init__',forbidden),patch.object(sys,'argv',[str(root/'run.py'),'--mirsa-update'])):stack.enter_context(item)
 try:runpy.run_path(str(root/'run.py'),run_name='__main__')
 except SystemExit as error:assert error.code==1
 else:raise AssertionError('CLI failed to stop')
 advisory=mode in ('late-vpn-valid','missing-entitlements','team-missing','team-list','team-different','team-meta-different','team-meta-bool','team-malicious')
 assert calls==(['lookup','public-catalog']if advisory else ['lookup']),calls
 assert not(Path(tmp)/'.mirsa/signcheck/apple-login-attempted').exists()
print('STARTUP-CLI-PTY-OK',flush=True)
'''
class StartupPTY(unittest.TestCase):
 def test_cli_fixed_labels_without_credentials_and_terminal_restored(self):
    root=Path(__file__).resolve().parent
    for mode,expected in [('native-preflight',b'stage=device-connection substage=install-preflight local_class=IsolationError protocol_error=none preflight_reason=plugins-dictionary preflight_component=main preflight_team=valid'),('missing-entitlements',b'stage=anisette-catalog'),('malformed-snapshot',b'stage=device-metadata substage=device-snapshot-read'),('lookup-failure',b'stage=device-connection substage=install-preflight local_class=OperationError'),('late-vpn-empty',b'stage=device-connection substage=install-preflight local_class=IsolationError protocol_error=none preflight_reason=catalog-incomplete preflight_component=catalog preflight_team=unavailable'),('late-vpn-valid',b'stage=anisette-catalog'),('team-missing',b'stage=anisette-catalog'),
        ('team-list',b'stage=anisette-catalog'),
        ('team-different',b'stage=anisette-catalog'),
        ('team-meta-different',b'stage=anisette-catalog'),
        ('team-meta-bool',b'stage=anisette-catalog'),
        ('team-malicious',b'stage=anisette-catalog')]:
        master,slave=pty.openpty();proc=None;raw=b''
        try:
            fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH',30,180,0,0));before=termios.tcgetattr(slave)
            env=dict(os.environ,TERM='xterm-256color',PYTHONPATH=str(root/'vendor')+os.pathsep+str(root),PYTHONDONTWRITEBYTECODE='1')
            proc=subprocess.Popen([sys.executable,'-c',CHILD,mode],cwd=str(root),stdin=slave,stdout=slave,stderr=slave,env=env)
            deadline=time.monotonic()+20
            while proc.poll()is None:
                self.assertLess(time.monotonic(),deadline,raw.decode(errors='replace'))
                if select.select([master],[],[],.05)[0]:raw+=os.read(master,65536)
            while select.select([master],[],[],0)[0]:raw+=os.read(master,65536)
            self.assertEqual(proc.returncode,0,raw.decode(errors='replace'))
            self.assertIn(b'STARTUP-CLI-PTY-OK',raw);self.assertIn(expected,b' '.join(raw.split()))
            for secret in (b'PRIVATE-',b'Apple ID',b'Verification code',b'<script>',b'\xe2\x80\xae'):self.assertNotIn(secret,raw)
            if mode in ('missing-entitlements','team-missing','team-list','team-different','team-meta-different','team-meta-bool','team-malicious'):
                self.assertIn(b'Installed identity differences are warnings only.',raw)
            self.assertEqual(before[:6],termios.tcgetattr(slave)[:6])
        finally:
            if proc and proc.poll()is None:proc.kill();proc.wait()
            os.close(master);os.close(slave)
if __name__=='__main__':unittest.main()
