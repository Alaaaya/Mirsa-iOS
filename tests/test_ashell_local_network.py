"""No real network, iOS actions, permission changes or pairing."""
import importlib.util
import os
from pathlib import Path
import socket
import sys
import unittest
from unittest.mock import Mock, patch
import errno

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "ashell-port-installer"))
from device_transport.local_network import prepare_local_network, LocalNetworkError, PERMISSION_HINT

class PermissionTests(unittest.TestCase):
    def setUp(self):
        self.env = patch.dict(os.environ, {"TERM_PROGRAM": "a-Shell"})
        self.env.start()
        self.info = {"wifi": {"addr": "192.168.1.23", "iface": "en0"}}
        self.sock = Mock()
        self.sock.sendto.side_effect = lambda packet, where: len(packet)
        self.factory = Mock(return_value=self.sock)
        self.lines = []

    def tearDown(self):
        self.env.stop()

    def run_probe(self, **kwargs):
        return prepare_local_network(self.lines.append, info=kwargs.get("info", self.info),
                                     socket_factory=self.factory)

    def test_foreground_one_own_wifi_query_and_no_false_permission_claim(self):
        self.assertIs(self.run_probe(), self.info)
        self.factory.assert_called_once_with(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.sendto.assert_called_once()
        packet, target = self.sock.sendto.call_args.args
        self.assertEqual(target, ("192.168.1.23", 5353))
        self.assertIn(b"_remotepairing-pairable-host", packet)
        self.sock.close.assert_called_once()
        self.assertIn("a-Shell", self.lines[0])
        self.assertIn("الشبكة المحلية", self.lines[0])
        self.assertIn("مو تأكيد", self.lines[-1])

    def test_no_wifi_or_wrong_interface_no_socket(self):
        for wifi in (None, {}, {"addr":"127.0.0.1"}, {"addr":"0.0.0.0"},
                     {"addr":"224.0.0.251"}, {"addr":"169.254.1.1"},
                     {"addr":"10.7.1.1","iface":"utun3"}, {"addr":"192.168.1.1","iface":"?"},
                     {"addr":"192.168.1.1","iface":"en1"}, {"addr":"not an ip"}):
            with self.assertRaises(LocalNetworkError):
                self.run_probe(info={"wifi":wifi})
        self.factory.assert_not_called()

    def test_denied_cannot_claim_permission_and_never_retries(self):
        for code in (errno.EPERM, errno.EACCES):
            self.sock.reset_mock()
            self.sock.sendto.side_effect = OSError(code,"sensitive raw error")
            with self.assertRaises(LocalNetworkError) as caught:
                self.run_probe()
            self.assertIn("مرفوض", caught.exception.user_message)
            self.assertNotIn("sensitive", str(caught.exception))
            self.sock.sendto.assert_called_once()
            self.sock.close.assert_called_once()

    def test_other_error_and_short_send_stop_and_close(self):
        for effect in (OSError(errno.ENETUNREACH,"private"), lambda *a:0):
            self.sock.reset_mock()
            self.sock.sendto.side_effect = effect
            with self.assertRaises(LocalNetworkError):
                self.run_probe()
            self.sock.sendto.assert_called_once()
            self.sock.close.assert_called_once()

    def test_non_ashell_never_executes_bridge_or_opens_socket(self):
        with patch.dict(os.environ, {"TERM_PROGRAM":"test"}):
            with self.assertRaises(LocalNetworkError):
                self.run_probe()
        self.factory.assert_not_called()

    def test_prompt_hint_before_first_datagram(self):
        def send(packet, where):
            self.assertEqual(self.lines, [PERMISSION_HINT])
            return len(packet)
        self.sock.sendto.side_effect = send
        self.run_probe()

if __name__ == "__main__":
    unittest.main()
