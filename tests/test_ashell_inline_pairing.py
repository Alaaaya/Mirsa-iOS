"""Same-command pairing regressions. No device, Apple or external network."""
import contextlib
import importlib.util
import os
from pathlib import Path
import socket
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1] / 'ashell-port-installer'
sys.path[:0] = [str(ROOT / 'app'), str(ROOT / 'app/vendor'), str(ROOT)]
spec = importlib.util.spec_from_file_location('inline_pair_app', ROOT / 'app/run.py')
app = importlib.util.module_from_spec(spec)
spec.loader.exec_module(app)
import device_transport
from device_transport.device.rppairing import NotPaired
from device_transport.pairing.identity import HostIdentity, PairingRecord, Peer

class InlinePairingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.path = self.root / 'pairing.plist'
        self.stack = contextlib.ExitStack()
        self.addCleanup(self.stack.close)
        self.output = self.stack.enter_context(patch.object(app, 'progress'))
        self.styled = self.stack.enter_context(patch.object(app.ui, 'show_pairing_code'))
        self.stack.enter_context(patch.object(app.ui, 'active', return_value=None))
        self.stack.enter_context(patch.object(app.ui, 'started', return_value=True))
        self.begin = self.stack.enter_context(patch.object(app.ui, 'begin'))
        self.prompt = self.stack.enter_context(patch.object(app, 'timed_choice_prompt', return_value=''))
        self.pair = self.stack.enter_context(patch.object(device_transport, 'pair', side_effect=self.save_pair))
        self.stack.enter_context(patch.object(socket, 'create_connection', side_effect=AssertionError('network forbidden')))
        self.stack.enter_context(patch.object(socket.socket, 'connect', side_effect=AssertionError('network forbidden')))

    def save_pair(self, *args, **kwargs):
        kwargs['emit_code']('135790')
        record = PairingRecord(HostIdentity.generate(), Peer(udid='0'*40, identifier='peer', public_key=b'p'*32))
        self.path.write_bytes(record.to_xml())
        self.path.chmod(0o600)

    def prepare(self, **kwargs):
        return app.prepare_device_pairing(self.root, **kwargs)

    def test_new_device_pairs_inline_without_repair_prompt(self):
        check = Mock()
        network = {'wifi': {'addr': '192.0.2.1'}}
        self.prepare(background_check=check, net_info=network)
        self.pair.assert_called_once()
        self.prompt.assert_not_called()
        self.assertIs(self.pair.call_args.kwargs['net_info'], network)
        self.assertIs(self.pair.call_args.kwargs['check_active'], check)
        self.assertGreaterEqual(check.call_count, 3)
        self.begin.assert_called_once_with('device')
        app._check_pairing(self.root)

    def test_valid_pair_is_reused_without_pair_or_prompt(self):
        self.save_pair(emit_code=lambda pin: None)
        self.prepare()
        self.pair.assert_not_called()
        self.prompt.assert_not_called()

    def test_corrupt_pair_default_no_preserves_exact_bytes(self):
        self.path.write_bytes(b'old-private-pair')
        with self.assertRaises(app.PairingRequired): self.prepare()
        self.assertEqual(self.path.read_bytes(), b'old-private-pair')
        self.pair.assert_not_called()
        self.assertEqual(self.prompt.call_args.args[0].options[0][1], '')

    def test_corrupt_pair_yes_repairs_and_continues(self):
        self.path.write_bytes(b'old-private-pair')
        self.prompt.return_value = 'y'
        self.prepare()
        self.pair.assert_called_once()
        app._check_pairing(self.root)

    def test_empty_record_is_not_first_run(self):
        self.path.touch(mode=0o600)
        with self.assertRaises(app.PairingRequired): self.prepare()
        self.prompt.assert_called_once()
        self.pair.assert_not_called()

    def test_dangling_symlink_is_not_first_run(self):
        self.path.symlink_to(self.root / 'absent')
        with self.assertRaises(app.PairingRequired): self.prepare()
        self.prompt.assert_called_once()
        self.assertTrue(self.path.is_symlink())
        self.pair.assert_not_called()

    def test_public_permissions_are_not_first_run(self):
        self.save_pair(emit_code=lambda pin: None)
        self.path.chmod(0o644)
        with self.assertRaises(app.PairingRequired): self.prepare()
        self.prompt.assert_called_once()
        self.pair.assert_not_called()

    def test_directory_is_not_first_run(self):
        self.path.mkdir()
        with self.assertRaises(app.PairingRequired): self.prepare()
        self.prompt.assert_called_once()
        self.pair.assert_not_called()

    def test_permission_error_is_not_first_run(self):
        with patch.object(Path, 'lstat', side_effect=PermissionError()):
            with self.assertRaises(app.PairingRequired): self.prepare()
        self.prompt.assert_called_once()
        self.pair.assert_not_called()

    def test_cancelled_or_failed_pair_does_not_retry(self):
        for exc in (KeyboardInterrupt(), ConnectionError(), TimeoutError()):
            self.pair.reset_mock()
            self.pair.side_effect = exc
            with self.assertRaises(type(exc)): self.prepare()
            self.pair.assert_called_once()
            self.assertFalse(self.path.exists())

    def test_background_loss_prevents_pair(self):
        with self.assertRaises(RuntimeError):
            self.prepare(background_check=Mock(side_effect=RuntimeError('lost')))
        self.pair.assert_not_called()

    def test_invalid_pin_refuses_without_display(self):
        self.pair.side_effect = lambda *a, **kw: kw['emit_code']('PRIVATE_BAD_PIN')
        with self.assertRaises(app.BoundaryError): self.prepare()
        self.styled.assert_not_called()
        self.assertNotIn('PRIVATE_BAD_PIN', str(self.output.call_args_list))

    def test_pin_is_local_display_only(self):
        self.prepare()
        self.styled.assert_called_once_with('135790')
        self.assertNotIn('135790', str(self.output.call_args_list))

    def test_pin_uses_dashboard_without_closing_it(self):
        board = Mock()
        with patch.object(app.ui, 'active', return_value=board): self.prepare()
        self.assertEqual(board.pairing_code.call_args_list, [unittest.mock.call('135790'), unittest.mock.call(None)])
        board.above.assert_not_called()
        board.close.assert_not_called()
        self.styled.assert_not_called()

    def test_pin_cleared_after_pairing_failure_without_diagnostic_output(self):
        board = Mock()
        def interrupted(*args, **kwargs):
            kwargs['emit_code']('135790')
            raise KeyboardInterrupt()
        self.pair.side_effect = interrupted
        with patch.object(app.ui, 'active', return_value=board):
            with self.assertRaises(KeyboardInterrupt): self.prepare()
        self.assertEqual(board.pairing_code.call_args_list, [unittest.mock.call('135790'), unittest.mock.call(None)])
        self.assertNotIn('135790', str(self.output.call_args_list))
        board.above.assert_not_called()
        board.close.assert_not_called()

    def test_untrusted_live_pair_yes_repairs_once_before_yield(self):
        self.save_pair(emit_code=lambda pin: None)
        self.prompt.return_value = 'y'
        value = object()
        @contextlib.contextmanager
        def connected(): yield value
        with patch.object(device_transport, 'open_transport', side_effect=[NotPaired(), connected()]) as opened:
            with app._open_transport(self.root) as actual: self.assertIs(actual, value)
        self.assertEqual(opened.call_count, 2)
        self.pair.assert_called_once()
        self.prompt.assert_called_once()

    def test_untrusted_live_pair_no_never_reconnects(self):
        self.save_pair(emit_code=lambda pin: None)
        with patch.object(device_transport, 'open_transport', side_effect=NotPaired()) as opened:
            with self.assertRaises(app.PairingRequired):
                with app._open_transport(self.root): self.fail('must not yield')
        opened.assert_called_once()
        self.pair.assert_not_called()

    def test_second_trust_failure_does_not_loop(self):
        self.save_pair(emit_code=lambda pin: None)
        self.prompt.return_value = 'y'
        with patch.object(device_transport, 'open_transport', side_effect=NotPaired()) as opened:
            with self.assertRaises(NotPaired):
                with app._open_transport(self.root): pass
        self.assertEqual(opened.call_count, 2)
        self.pair.assert_called_once()

    def test_nontrust_network_error_does_not_repair_or_retry(self):
        self.save_pair(emit_code=lambda pin: None)
        with patch.object(device_transport, 'open_transport', side_effect=TimeoutError()) as opened:
            with self.assertRaises(TimeoutError):
                with app._open_transport(self.root): pass
        opened.assert_called_once()
        self.prompt.assert_not_called()
        self.pair.assert_not_called()

    def test_trust_failure_after_yield_never_retries_install_body(self):
        self.save_pair(emit_code=lambda pin: None)
        @contextlib.contextmanager
        def connected(*a, **kw): yield object()
        with patch.object(device_transport, 'open_transport', side_effect=connected) as opened:
            with self.assertRaises(NotPaired):
                with app._open_transport(self.root): raise NotPaired()
        opened.assert_called_once()
        self.pair.assert_not_called()
        self.prompt.assert_not_called()

    def test_arabic_and_english_pairing_copy(self):
        from terminal_locale import tr
        for text in ('Pairing code', 'Secure pairing saved. Continuing with Mirsa installation.',
                     'Saved pairing is invalid or no longer trusted. Explicitly re-pair this device now? [y/N]'):
            self.assertEqual(tr(text, 'en'), text)
            self.assertNotEqual(tr(text, 'ar'), text)

if __name__ == '__main__': unittest.main()
