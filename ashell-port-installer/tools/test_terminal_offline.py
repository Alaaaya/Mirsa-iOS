"""Run payload suites isolated with only crypto top-level ambient imports."""
import importlib.abc,importlib.machinery,importlib.util,json,os,pathlib,socket,sys,unittest
root=pathlib.Path(sys.argv[1]);app=pathlib.Path(sys.argv[2]);crypto=sys.argv[3]
assert sys.flags.isolated and sys.flags.no_site
class OnlyCrypto(importlib.abc.MetaPathFinder):
 def find_spec(self, fullname,path=None,target=None):
  if path is None and fullname in {'cryptography','cffi','_cffi_backend','pycparser'}:
   return importlib.machinery.PathFinder.find_spec(fullname,[crypto])
sys.meta_path.insert(0,OnlyCrypto())
def no(*a,**kw):raise AssertionError('Network forbidden')
original_connect=socket.socket.connect
original_connect_ex=socket.socket.connect_ex
def limited_connect(sock,address):
 if not isinstance(address,tuple) or address[0] not in ('127.0.0.1','::1'):
  return no()
 return original_connect(sock,address)
def limited_connect_ex(sock,address):
 if not isinstance(address,tuple) or address[0] not in ('127.0.0.1','::1'):
  return no()
 return original_connect_ex(sock,address)
socket.socket.connect=limited_connect;socket.socket.connect_ex=limited_connect_ex
sys.dont_write_bytecode=True
sys.path[:0]=[str(app),str(app/'vendor'),str(app.parent)]
import cryptography
print('crypto',cryptography.__version__)
files=['tests/test_transport_auth.py','tests/test_transport_wire.py','tests/test_app_ashell.py','tests/test_ashell_certificate_quota.py','tests/test_ashell_terminal_design.py','ashell-port-installer/tests/test_transport_adapter.py','ashell-port-installer/tests/test_ashell_keepalive.py','tests/test_ashell_local_network.py','ashell-installer/tests/test_sign.py']
suite=unittest.TestSuite()
for i,file in enumerate(files):
 spec=importlib.util.spec_from_file_location('suite'+str(i),root/file);m=importlib.util.module_from_spec(spec);sys.modules[spec.name]=m;spec.loader.exec_module(m)
 suite.addTests(unittest.defaultTestLoader.loadTestsFromModule(m))
for name,module in tuple(sys.modules.items()):
 if name.split('.')[0] in {'mirsa_ashell','mirsa_progress','terminal_locale','mirsa_tui','device_transport'}:
  file=getattr(module,'__file__',None)
  assert file is None or pathlib.Path(file).resolve().is_relative_to(app.parent.resolve()), (name,file)
assert not any('site-packages' in p or 'dist-packages' in p for p in sys.path)
result=unittest.TextTestRunner(verbosity=1).run(suite)
print('OFFLINE',result.testsRun,'failed',len(result.failures),'errors',len(result.errors))
raise SystemExit(not result.wasSuccessful())
