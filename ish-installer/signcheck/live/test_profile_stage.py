"""Profile stage: bounded read-only retry, idempotent reuse, visible sub-steps,
and a certificate without a local private key never causes a revocation."""
import socket
import unittest
from types import SimpleNamespace
from unittest.mock import patch
from urllib.error import HTTPError, URLError
from mirsa_ashell import devsession, provisioning as p, certificate_choice as cc
from mirsa_ashell.devsession import DeveloperError, DeveloperSession
from mirsa_ashell.errors import BoundaryError

TEAM = SimpleNamespace(team_id="S72V3W2Y49")  # synthetic fixture only


class Session(DeveloperSession):
    def __init__(self, script):
        self.script = script
        self.calls = []
    def _request(self, endpoint, body, ios):
        self.calls.append(endpoint)
        step = self.script[endpoint].pop(0) if isinstance(self.script[endpoint], list) else self.script[endpoint]
        if isinstance(step, BaseException):
            raise step
        return step(body) if callable(step) else step


class BoundedRetry(unittest.TestCase):
    def setUp(self):
        self.sleep = patch.object(devsession.time, "sleep").start()
        self.addCleanup(patch.stopall)
        patch("builtins.print").start()

    def test_read_only_retried_once_then_succeeds(self):
        s = Session({"listDevices": [TimeoutError(), {"devices": []}]})
        self.assertEqual(p.list_devices(s, TEAM), [])
        self.assertEqual(s.calls, ["listDevices", "listDevices"])
        self.assertLessEqual(self.sleep.call_args[0][0], devsession.RETRY_BACKOFF_CAP)

    def test_read_only_bounded_and_python39_socket_timeout(self):
        s = Session({"listAppIds": [socket.timeout(), socket.timeout(), {"appIds": []}]})
        with self.assertRaises(OSError):
            p.list_app_ids(s, TEAM)
        self.assertEqual(s.calls.count("listAppIds"), devsession.MAX_ATTEMPTS)

    def test_mutations_never_resent(self):
        for endpoint, call in (("addAppId", lambda s: p.add_app_id(s, TEAM, "x", "Mirsa")),
                               ("submitDevelopmentCSR", lambda s: p.submit_development_csr(s, TEAM, b"csr")),
                               ("revokeDevelopmentCert", lambda s: p.revoke_development_cert(s, TEAM, "01")),
                               ("assignApplicationGroupToAppId",
                                lambda s: p.assign_app_group(s, TEAM, SimpleNamespace(app_id_id="A"), "G"))):
            s = Session({endpoint: [TimeoutError(), {}]})
            with self.assertRaises(TimeoutError):
                call(s)
            self.assertEqual(s.calls, [endpoint])
        self.sleep.assert_not_called()

    def test_apple_codes_auth_and_tls_not_retried(self):
        for exc in (DeveloperError(9401), HTTPError("u", 401, "m", {}, None),
                    HTTPError("u", 429, "m", {}, None), URLError(__import__("ssl").SSLError())):
            s = Session({"listDevices": [exc, {"devices": []}]})
            with self.assertRaises(type(exc)):
                p.list_devices(s, TEAM)
            self.assertEqual(s.calls, ["listDevices"])


class Reuse(unittest.TestCase):
    def setUp(self):
        patch("builtins.print").start(); self.addCleanup(patch.stopall)
        self.lines = []
        patch.object(p, "progress_sink", self.lines.append).start()

    def test_existing_app_ids_reused_without_add(self):
        ids = {"appIds": [{"appIdId": "A1", "identifier": "com.alaa.mirsa.S72V3W2Y49", "name": "Other name",
                           "features": {p.APP_GROUP_FEATURE: True}}], "availableQuantity": 0}
        s = Session({"listAppIds": ids})
        out = p.register_app_ids(s, TEAM, {"com.alaa.mirsa.S72V3W2Y49": "Mirsa"})
        self.assertEqual(out["com.alaa.mirsa.S72V3W2Y49"].app_id_id, "A1")
        self.assertNotIn("addAppId", s.calls)
        self.assertTrue(p.app_group_feature_enabled(out["com.alaa.mirsa.S72V3W2Y49"]))
        self.assertTrue(any("reusing existing App ID" in l for l in self.lines))

    def test_lost_add_response_reuses_created_app_id_without_resubmit(self):
        created = {"appIds": [{"appIdId": "A2", "identifier": "com.alaa.mirsa.S72V3W2Y49.liveactivity"}]}
        s = Session({"listAppIds": [{"appIds": [], "availableQuantity": 9}, created, created],
                     "addAppId": [ConnectionResetError()]})
        out = p.register_app_ids(s, TEAM, {"com.alaa.mirsa.S72V3W2Y49.liveactivity": "Mirsa"})
        self.assertEqual(out["com.alaa.mirsa.S72V3W2Y49.liveactivity"].app_id_id, "A2")
        self.assertEqual(s.calls.count("addAppId"), 1)

    def test_app_id_limit_is_clear_error_not_loop(self):
        s = Session({"listAppIds": {"appIds": [], "availableQuantity": 0}})
        with self.assertRaises(BoundaryError):
            p.register_app_ids(s, TEAM, {"com.alaa.mirsa.S72V3W2Y49": "Mirsa"})
        self.assertEqual(s.calls, ["listAppIds"])

    def test_existing_group_reused(self):
        g = {"identifier": "group.com.alaa.mirsa.S72V3W2Y49", "applicationGroup": "ABC123"}
        s = Session({"listApplicationGroups": {"applicationGroupList": [g]}})
        self.assertEqual(p.ensure_app_group(s, TEAM, "Mirsa", g["identifier"]), g)
        self.assertNotIn("addApplicationGroup", s.calls)


class MissingLocalKey(unittest.TestCase):
    def test_foreign_certificate_triggers_new_csr_never_revoke(self):
        key = p.generate_private_key()
        foreign = SimpleNamespace(cert_der=b"x", serial_number="01", certificate_id="C0",
                                  machine_name="Mirsa", expiration_date=None, name="old")
        lines, revoked, prompts = [], [], []
        with patch.object(p, "progress_sink", lines.append), \
                patch.object(cc, "certificates", side_effect=[[foreign], [foreign]]), \
                patch.object(cc, "local_keys", return_value=iter(())), \
                patch.object(p, "submit_development_csr", side_effect=DeveloperError(7460)), \
                patch.object(p, "revoke_development_cert", side_effect=lambda *a: revoked.append(a)):
            # Unanswered/timeout screen returns the safe "" default.
            with self.assertRaises(BoundaryError):
                cc.retrieve(object(), TEAM, key, "/nonexistent", lambda prompt: prompts.append(prompt) or "")
        self.assertEqual(revoked, [])
        self.assertEqual(len(prompts), 1)
        self.assertEqual(prompts[0].options[0][1], "")
        self.assertTrue(any("none matches a private key" in l for l in lines))
        self.assertTrue(any("nothing revoked" in l for l in lines))

    def test_timed_tui_requires_safe_default_first(self):
        import mirsa_tui
        bad = mirsa_tui.Prompt("x", kind="choice", options=(("Yes, revoke", "revoke-one"),))
        with self.assertRaises(ValueError):
            mirsa_tui.text_prompt(bad, timeout=1)


class TimedScreen(unittest.TestCase):
    def test_unanswered_screen_returns_safe_default(self):
        import time, mirsa_tui
        from prompt_toolkit.input import create_pipe_input
        from prompt_toolkit.output import DummyOutput
        prompt = mirsa_tui.Prompt("Certificate limit", kind="choice",
                                  options=(("Cancel without revoking", ""), ("Revoke", "revoke-one")))
        with create_pipe_input() as pipe:
            start = time.monotonic()
            result = mirsa_tui.choice_form(prompt, input=pipe, output=DummyOutput()).run(timeout=0.3, default="")
        self.assertEqual(result, "")
        self.assertLess(time.monotonic() - start, 5)


if __name__ == "__main__":
    unittest.main()
