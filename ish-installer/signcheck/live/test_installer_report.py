"""Offline tests only; no real diagnostic POST is permitted."""
import contextlib
import io
import json
import os
import hashlib
from email.message import Message
from unittest.mock import MagicMock
import unittest
from unittest.mock import patch
from vendor.mirsa_ashell import installer_report as reporter

COMMIT = "a" * 40
SUMMARY = "stage=device-install substage=install-status local_class=DeviceInstallError protocol_error=ApplicationVerificationFailed"

class InstallerReportTests(unittest.TestCase):
    def setUp(self):
        reporter._attempted = False
        endpoint = patch.object(reporter, "ENDPOINT", "")
        endpoint.start()
        self.addCleanup(endpoint.stop)

    def test_fixed_ios_message_only(self):
        payload = reporter.build_payload(SUMMARY + " ios_message=secret@example.org", COMMIT)
        self.assertEqual(payload["ios_message"], "iOS could not verify the application")
        self.assertNotIn("secret", json.dumps(payload))

    def test_team_values_redacted(self):
        payload = reporter.build_payload(SUMMARY + " team_source=TeamIdentifier team_entitlement=string:value=S72V3W2Y49 team_metadata=missing", COMMIT)
        self.assertEqual(payload["team_entitlement"], "string:redacted")
        self.assertNotIn("S72V3W2Y49", json.dumps(payload))

    def test_secret_fields_ignored(self):
        secret = " user=person@example.org password=abc token=xyz UDID=123 cookie=456 cert=789"
        self.assertEqual(reporter.build_payload(SUMMARY, COMMIT), reporter.build_payload(SUMMARY + secret, COMMIT))

    def test_hostile_known_fields_rejected(self):
        for field in ("stage", "substage", "local_class", "protocol_error", "team_source", "team_entitlement", "team_metadata"):
            with self.subTest(field=field):
                self.assertIsNone(reporter.build_payload(SUMMARY + " " + field + "=secret@example.org", COMMIT))

    def test_commit_validation(self):
        for bad in (None, "", "a"*39, "a"*41, "G"*40, "secret@example.org", {}, 42):
            with patch.dict(os.environ, {}, clear=True):
                self.assertIsNone(reporter.build_payload(SUMMARY, bad))

    def test_environment_commit(self):
        with patch.dict(os.environ, {"MIRSA_INSTALLER_COMMIT": COMMIT}):
            self.assertEqual(reporter.build_payload(SUMMARY)["installer_commit"], COMMIT)

    def test_input_type_and_bounds(self):
        for value in (None, {}, [], 123, "x"*4097, "stage=unknown"):
            self.assertIsNone(reporter.build_payload(value, COMMIT))

    def test_no_duplicate_fields(self):
        self.assertIsNone(reporter.build_payload(SUMMARY + " stage=startup", COMMIT))

    def test_no_network_or_false_success(self):
        out = io.StringIO()
        with patch("urllib.request.OpenerDirector.open", side_effect=AssertionError("network prohibited")), contextlib.redirect_stdout(out):
            self.assertFalse(reporter.report_once(SUMMARY, COMMIT))
            self.assertFalse(reporter.report_once(SUMMARY, COMMIT))
        self.assertEqual(out.getvalue().count(reporter.UNAVAILABLE_MESSAGE), 1)
        self.assertNotIn(reporter.SUCCESS_MESSAGE, out.getvalue())

    def test_missing_commit_disabled_no_network(self):
        messages = []
        with patch.dict(os.environ, {}, clear=True), patch("urllib.request.OpenerDirector.open", side_effect=AssertionError("network prohibited")):
            self.assertFalse(reporter.report_once(SUMMARY, emit=messages.append))
        self.assertEqual(messages, [reporter.UNAVAILABLE_MESSAGE])
        self.assertEqual(reporter.ENDPOINT, "")

    def test_compatibility_api_shares_once_guard(self):
        messages = []
        self.assertFalse(reporter.report_failure_once(SUMMARY, COMMIT, emit=messages.append))
        self.assertFalse(reporter.report_once(SUMMARY, COMMIT, emit=messages.append))
        self.assertEqual(messages, [reporter.UNAVAILABLE_MESSAGE])

    def test_disabled_status_json(self):
        status = json.loads(json.dumps(reporter.reporting_status()))
        self.assertIs(status["enabled"], False)
        self.assertIs(status["endpoint_configured"], False)
        self.assertEqual(status["reason"], "no-authorized-public-installer-ingest")

    def test_fixed_launcher_vocabulary(self):
        for substage in ("payload-download", "payload-extraction"):
            payload = reporter.build_payload("stage=launcher substage=" + substage, COMMIT)
            self.assertEqual(payload["stage"], "launcher")

    def test_no_recursion_after_output_failure(self):
        with patch("builtins.print", side_effect=OSError("private raw detail")) as output:
            self.assertFalse(reporter.report_once(SUMMARY, COMMIT, emit=output))
            self.assertFalse(reporter.report_once(SUMMARY, COMMIT, emit=output))
        self.assertEqual(output.call_count, 1)

    def test_cancel_safe_once(self):
        with patch("builtins.print", side_effect=KeyboardInterrupt) as output:
            self.assertFalse(reporter.report_once(SUMMARY, COMMIT, emit=output))
            self.assertFalse(reporter.report_once(SUMMARY, COMMIT, emit=output))
        self.assertEqual(output.call_count, 1)

class InstallerTransportTests(unittest.TestCase):
    def setUp(self):
        reporter._attempted = False
        p = patch.object(reporter, "ENDPOINT", "https://stupendously-permissively-tender-binturong.kitten.space/public/installer-diagnostic")
        p.start()
        self.addCleanup(p.stop)

    def response(self, ack, status=202):
        r = MagicMock()
        r.status = status
        r.headers = Message()
        r.headers["Content-Type"] = "application/json"
        r.read.return_value = ack
        r.__enter__.return_value = r
        return r

    def wire(self):
        return json.dumps(reporter.build_payload(SUMMARY, COMMIT), sort_keys=True, separators=(",", ":"), ensure_ascii=True).encode("ascii")

    def ack(self):
        return {"accepted": True, "eventId": "ins_"+hashlib.sha256(self.wire()).hexdigest(), "replayed": False}

    def test_success_exact_ack_and_single_post(self):
        messages = []
        response = self.response(json.dumps(self.ack()).encode())
        opener = MagicMock()
        opener.open.return_value = response
        with patch.object(reporter, "build_opener", return_value=opener):
            self.assertTrue(reporter.report_failure_once(SUMMARY, COMMIT, emit=messages.append))
            self.assertFalse(reporter.report_failure_once(SUMMARY, COMMIT, emit=messages.append))
        self.assertEqual(messages, [reporter.SUCCESS_MESSAGE])
        self.assertEqual(opener.open.call_count, 1)
        request = opener.open.call_args.args[0]
        self.assertEqual(request.data, self.wire())
        self.assertEqual(opener.open.call_args.kwargs["timeout"], 5)
        self.assertNotIn("Authorization", request.headers)

    def test_bad_ack_never_claimed(self):
        cases = [(b"invalid",202), (b"{}",202), (b"[]",202), (json.dumps(self.ack()).encode(),200), (b"x"*4097,202)]
        for key,value in (("accepted",False),("accepted",1),("eventId","ins_"+"f"*64),("replayed","false"),("token","unexpected")):
            ack = self.ack(); ack[key] = value
            cases.append((json.dumps(ack).encode(),202))
        for raw,status in cases:
            reporter._attempted=False
            opener=MagicMock();opener.open.return_value=self.response(raw,status)
            messages=[]
            with patch.object(reporter,"build_opener",return_value=opener):
                self.assertFalse(reporter.report_failure_once(SUMMARY,COMMIT,emit=messages.append))
            self.assertEqual(messages,[reporter.UNAVAILABLE_MESSAGE])

    def test_timeout_and_cancellation_no_retry(self):
        for error in (TimeoutError("secret"),KeyboardInterrupt()):
            reporter._attempted=False
            messages=[]
            with patch.object(reporter,"_post",side_effect=error) as post:
                self.assertFalse(reporter.report_failure_once(SUMMARY,COMMIT,emit=messages.append))
                self.assertFalse(reporter.report_failure_once(SUMMARY,COMMIT,emit=messages.append))
                self.assertEqual(post.call_count,1)
            self.assertEqual(messages,[reporter.UNAVAILABLE_MESSAGE])

    def test_missing_commit_never_posts(self):
        with patch.dict(os.environ,{},clear=True),patch.object(reporter,"_post") as post:
            self.assertFalse(reporter.report_failure_once(SUMMARY,emit=lambda _:None))
            post.assert_not_called()

    def test_no_redirect(self):
        self.assertIsNone(reporter._NoRedirect().redirect_request(None,None,302,"",{},"https://example.org"))

if __name__ == "__main__":
    unittest.main()
