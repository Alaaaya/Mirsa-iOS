import sys,unittest,os
from pathlib import Path
root=Path(sys.argv[1]).resolve() if len(sys.argv)>1 else Path(__file__).resolve().parent;os.chdir(root);sys.path.insert(0,str(root));sys.path.insert(0,str(root/'vendor'))
# Seal real connections and DNS for entire process, also below mocks.
def audit(event,args):
 if event in ('socket.connect','socket.connect_ex','socket.getaddrinfo','socket.gethostbyname','socket.gethostbyaddr','socket.sendto','urllib.Request','http.client.connect'):
  raise RuntimeError('OFFLINE network boundary')
sys.addaudithook(audit)
import socket
try:socket.getaddrinfo('example.invalid',443)
except RuntimeError:pass
else:raise AssertionError('DNS not blocked')
suite=unittest.defaultTestLoader.discover('.',pattern='test*.py')
suite.addTests(unittest.defaultTestLoader.loadTestsFromName('vendor.tests.test_sign'))
r=unittest.TextTestRunner(verbosity=2).run(suite)
assert r.wasSuccessful()
