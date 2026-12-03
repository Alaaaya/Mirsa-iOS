import hashlib
import json
import plistlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import MagicMock,patch
import run
from mirsa_ashell.errors import BoundaryError

class Tests(unittest.TestCase):
    def test_ui_cancellation_never_consumes_attempt_or_creates_account(self):
        with tempfile.TemporaryDirectory() as tmp:
            home=Path(tmp)
            def device(args,**kw):Path(args[-1]).write_bytes(plistlib.dumps({'udid':'A'*40}))
            provider=MagicMock();provider.get_client_info.return_value={'client_info':'public','user_agent':'public'}
            provider.state.is_provisioned.return_value=True
            with patch.object(Path,'home',return_value=home),patch.object(run.sys.stdin,'isatty',return_value=True),patch.object(run.subprocess,'run',side_effect=device),patch.object(run,'servers',return_value=[{'url':'https://example.com','kind':2}]),patch.object(run,'NoResyncProvider',return_value=provider),patch('builtins.input',return_value=''),patch.object(run,'credential_form',side_effect=KeyboardInterrupt),patch.object(run,'AppleAccount') as account,patch.object(run,'login_once') as login:
                with self.assertRaises(KeyboardInterrupt):run.main()
                account.assert_not_called();login.assert_not_called()
                provider.provision.assert_not_called()
            self.assertFalse((home/'.mirsa/signcheck/apple-login-attempted').exists())

    def test_embedded_executable_and_all_tui_packages_are_pinned(self):
        pins=json.loads((run.ROOT/'vendor-pins.json').read_text());files={x['path']:x['sha256'] for x in pins['files']}
        for f in ('mirsa-test-install-i386','mirsa_tui.py','mirsa_progress.py','vendor/prompt_toolkit/__init__.py','vendor/wcwidth/__init__.py'):
            self.assertEqual(files[f],hashlib.sha256((run.ROOT/f).read_bytes()).hexdigest())
        self.assertEqual(pins['terminal_libraries'],{'prompt_toolkit':'3.0.52','wcwidth':'0.2.13','mouse_reporting':False})

    def test_tampered_executable_stops_before_any_device_or_account(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);(root/'mirsa-test-install-i386').write_bytes(b'tampered')
            (root/'vendor-pins.json').write_text(json.dumps({'files':[{'path':'mirsa-test-install-i386','sha256':'0'*64}]}))
            with patch.object(run,'ROOT',root),patch.object(run.subprocess,'run') as device,patch.object(run,'AppleAccount') as account:
                with self.assertRaises(BoundaryError):run.main()
                device.assert_not_called();account.assert_not_called()
