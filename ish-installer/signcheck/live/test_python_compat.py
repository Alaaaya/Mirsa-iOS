"""Actual-interpreter offline import and compatibility regressions."""
import ast
import importlib
import os
from pathlib import Path
import subprocess
import sys
import unittest
from urllib.error import HTTPError
from unittest.mock import patch

class Tests(unittest.TestCase):
    def test_production_entrypoint_and_entire_dependency_import_graph(self):
        root=Path(__file__).resolve().parent
        code="""
import sys, pathlib, importlib, pkgutil
root=pathlib.Path(sys.argv[1]);sys.path[:0]=[str(root),str(root/'vendor')]
def audit(event,args):
 if event in ('socket.connect','socket.connect_ex','socket.getaddrinfo','socket.gethostbyname','socket.gethostbyaddr','socket.sendto','urllib.Request','http.client.connect'):
  raise RuntimeError('OFFLINE')
sys.addaudithook(audit)
import run,mirsa_tui,prompt_toolkit,wcwidth,srp,six
for name in ('mirsa_ashell','wcwidth','srp'):
 package=importlib.import_module(name)
 for entry in pkgutil.walk_packages(package.__path__,name+'.'):
  importlib.import_module(entry.name)
# All cross-platform terminal production packages, including dynamic imports.
for entry in pkgutil.walk_packages(prompt_toolkit.__path__,'prompt_toolkit.'):
 if any(x in entry.name for x in ('win32','win32_types','windows','conemu','named_pipe','telnet','ssh','contrib','clipboard.pyperclip')):
  continue
 importlib.import_module(entry.name)
assert prompt_toolkit.__version__=='3.0.52'
assert sys.version_info>=(3,9)
print('FULL-IMPORT-OK',sys.version)
"""
        result=subprocess.run([sys.executable,'-c',code,str(root)],capture_output=True,text=True,timeout=20)
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertIn('FULL-IMPORT-OK',result.stdout)

    def test_unsupported_runtime_stops_before_any_dependency_import(self):
        source=(Path(__file__).resolve().parent/'run.py').read_text()
        tree=ast.parse(source);prefix=ast.Module(body=tree.body[:3],type_ignores=[])
        self.assertIsInstance(tree.body[2],ast.If)
        with patch.object(sys,'version_info',(3,8,20)):
            with self.assertRaisesRegex(SystemExit,'Python 3.9'):
                exec(compile(prefix,'runtime-guard','exec'),{})

    def test_closed_python39_http_error_never_delegates_diagnostic_metadata(self):
        from mirsa_ashell.net import error_summary,diagnostic_stage,diagnostic_substage
        class ClosedHTTPError(HTTPError):
            def __getattr__(self,name):
                if name.startswith(('_mirsa','apple_','safe_reason')):
                    raise KeyError('closed tempfile must not be queried')
                return super().__getattr__(name)
        error=ClosedHTTPError('https://gsa.apple.com/auth',401,'SECRET',{},None)
        with self.assertRaises(HTTPError):
            with diagnostic_stage('apple-account-auth'),diagnostic_substage('srp-init'):
                raise error
        summary=error_summary(error)
        self.assertIn('HTTP=401',summary)
        self.assertIn('stage=apple-account-auth',summary)
        self.assertIn('substage=srp-init',summary)
        self.assertNotIn('SECRET',summary)
