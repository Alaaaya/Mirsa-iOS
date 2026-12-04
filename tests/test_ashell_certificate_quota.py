"""Synthetic certificates and mocked portal only. No account or device access."""
import contextlib
import copy
from datetime import datetime, timedelta
import importlib.util
import socket
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1] / "ashell-port-installer"
sys.path[:0] = [str(ROOT / "app"), str(ROOT / "app/vendor"), str(ROOT)]
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.x509.oid import NameOID
from mirsa_ashell import certificate_choice as c, provisioning as p
from mirsa_ashell.devsession import DeveloperError
from mirsa_ashell.errors import BoundaryError
from mirsa_ashell.net import error_summary, exception_chain
import mirsa_tui as tui

TEAM = NS(team_id="A1B2C3D4E5")


def make_cert(key, serial, team=TEAM.team_id, expired=False):
    now = datetime.utcnow()
    names = [x509.NameAttribute(NameOID.COMMON_NAME, "Fixture")]
    if team:
        names.append(x509.NameAttribute(NameOID.ORGANIZATIONAL_UNIT_NAME, team))
    subject = x509.Name(names)
    der = (x509.CertificateBuilder().subject_name(subject).issuer_name(subject)
           .public_key(key.public_key()).serial_number(serial)
           .not_valid_before(now - timedelta(days=10))
           .not_valid_after(now + timedelta(days=-1 if expired else 10))
           .sign(key, hashes.SHA256()).public_bytes(serialization.Encoding.DER))
    return p.DevelopmentCertificate("id-" + str(serial), format(serial, "X"),
                                    "machine-id", "My machine", der, name="My certificate")


class Quota(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.key = p.generate_private_key()
        cls.other = p.generate_private_key()
        cls.a = make_cert(cls.other, 0xAA)
        cls.b = make_cert(cls.other, 0xBB)
        cls.new = make_cert(cls.key, 0xCC)
        cls.new.certificate_id = "new-id"

    def setUp(self):
        self.net = patch.object(socket, "create_connection", side_effect=AssertionError("No network"))
        self.net.start()
        self.addCleanup(self.net.stop)

    def flow(self, answers=("certificate-1", "revoke-selected-certificate"), lists=None,
             errors=None, revoke_error=None):
        self.prompts = []
        answer = iter(answers)
        def choose(prompt):
            self.prompts.append(prompt)
            value = next(answer, "")
            if isinstance(value, BaseException):
                raise value
            return value
        if lists is None:
            lists = [[self.a, self.b], [self.a, self.b], [self.a, self.b], [self.a], [self.a, self.new]]
        if errors is None:
            errors = [DeveloperError(7460), "new-id"]
        with contextlib.ExitStack() as stack:
            self.listing = stack.enter_context(patch.object(p, "list_development_certs", side_effect=lists))
            self.submit = stack.enter_context(patch.object(p, "submit_development_csr", side_effect=errors))
            self.revoke = stack.enter_context(patch.object(p, "revoke_development_cert", side_effect=revoke_error))
            self.emit = stack.enter_context(patch.object(c, "emit"))
            try:
                self.result = c.retrieve(None, TEAM, self.key, None, choose)
                self.error = None
            except (Exception, KeyboardInterrupt) as exc:
                self.result = None
                self.error = exc

    def unchanged(self):
        self.revoke.assert_not_called()
        self.assertEqual(self.submit.call_count, 1)

    def test_numbered_selection_then_explicit_button_one_revoke_one_new_csr(self):
        self.flow()
        self.assertIsNone(self.error)
        self.assertIs(self.result[0], self.new)
        self.revoke.assert_called_once_with(None, TEAM, "BB", selected=self.b, confirmed=True)
        self.assertEqual(self.submit.call_count, 2)
        self.assertEqual(self.listing.call_count, 5)
        self.assertEqual([q.kind for q in self.prompts], ["choice", "choice"])
        self.assertEqual(self.prompts[1].options[0][1], "")
        self.assertEqual(self.prompts[1].options[1], ("إلغاء هالشهادة", "revoke-selected-certificate"))
        self.assertIn("الرقم التسلسلي BB", self.prompts[1].message)
        self.assertTrue(self.prompts[0].options[1][0].startswith("1) "))
        self.assertIn("قد تتوقف", self.prompts[0].message)
        self.assertIn("الإنشاء", self.prompts[0].message)
        self.assertIn("الجهاز", self.prompts[0].message)
        self.assertIn("الانتهاء", self.prompts[0].message)

    def test_cancel_empty_invalid_and_multiselect_never_revoke(self):
        for answers in [("",), (None,), ("cancel",), ("certificate-9",),
                        ("certificate-0,certificate-1",), ([],),
                        ("certificate-1", ""), ("certificate-1", "yes"),
                        ("certificate-1", "revoke-one"), ("certificate-1", "REVOKE AA"), ("certificate-1", "REVOKE BB"),
                        ("certificate-1", "REVOKE BB "), ("certificate-1", True)]:
            with self.subTest(answers=answers):
                self.flow(answers=answers)
                self.assertIsInstance(self.error, BoundaryError)
                self.unchanged()
                self.assertIn("developer_code=7460", error_summary(self.error))

    def test_timeout_eof_keyboardinterrupt_both_screens_stop(self):
        for answer in (TimeoutError(), EOFError(), KeyboardInterrupt()):
            for answers in ((answer,), ("certificate-1", answer)):
                self.flow(answers=answers)
                self.assertIsNotNone(self.error)
                self.unchanged()

    def test_non7460_errors_do_not_offer_choice(self):
        for code in (35, 9999, 0, None):
            self.flow(errors=[DeveloperError(code)])
            self.assertIsInstance(self.error, DeveloperError)
            self.assertFalse(self.prompts)
            self.unchanged()

    def test_other_exception_no_choice_or_revoke(self):
        self.flow(errors=[TimeoutError("secret upstream")])
        self.assertIsInstance(self.error, TimeoutError)
        self.assertFalse(self.prompts)
        self.unchanged()

    def test_existing_key_reused_before_any_csr(self):
        self.flow(lists=[[self.new]])
        self.assertIsNone(self.error)
        self.submit.assert_not_called()
        self.revoke.assert_not_called()
        self.assertFalse(self.prompts)

    def test_refresh_after7460_reuses_key_without_prompt(self):
        self.flow(lists=[[self.a], [self.a, self.new]])
        self.assertIsNone(self.error)
        self.unchanged()
        self.assertFalse(self.prompts)

    def test_local_saved_key_reuse_preserved(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder); root.chmod(0o700)
            keys = root / "keys"; keys.mkdir(mode=0o700)
            keyfile = keys / "saved.der"
            keyfile.write_bytes(p.private_key_to_der(self.other)); keyfile.chmod(0o600)
            with patch.object(p, "list_development_certs", return_value=[self.a]), patch.object(p, "submit_development_csr") as submit, patch.object(p, "revoke_development_cert") as revoke:
                result = c.retrieve(None, TEAM, self.key, root, lambda _: self.fail("No prompt"))
            self.assertIs(result[0], self.a)
            submit.assert_not_called(); revoke.assert_not_called()

    def test_ambiguous_and_malformed_serial_no_mutation(self):
        for serial in ("00aa", "AA", "", "\x1bBB", "not-hex"):
            duplicate = copy.copy(self.a); duplicate.serial_number = serial
            items = [self.a, duplicate] if serial in ("00aa", "AA") else [duplicate]
            self.flow(answers=("certificate-0", "REVOKE AA"), lists=[items, items])
            self.assertIsInstance(self.error, BoundaryError)
            self.unchanged()

    def test_real_der_serial_must_match_portal(self):
        cert = copy.copy(self.b); cert.serial_number = "DD"
        self.flow(answers=("certificate-0", "REVOKE DD"), lists=[[cert], [cert]])
        self.assertIsInstance(self.error, BoundaryError); self.unchanged()

    def test_missing_der_or_ou_not_mutation_candidates(self):
        for cert in (p.DevelopmentCertificate("id", "AA", "", "", b"bad"),
                     make_cert(self.other, 0xAA, team="")):
            self.flow(answers=("certificate-0", "REVOKE AA"), lists=[[cert], [cert]])
            self.assertIsInstance(self.error, BoundaryError); self.unchanged()

    def test_team_mismatch_stops_even_before_csr(self):
        cert = make_cert(self.other, 0xAA, team="Z9Y8X7W6V5")
        self.flow(lists=[[cert]])
        self.assertIsInstance(self.error, BoundaryError)
        self.revoke.assert_not_called(); self.submit.assert_not_called()

    def test_invalid_team_never_mutates(self):
        for team in (None, NS(team_id=""), NS(team_id="bad\x1b")):
            with patch.object(p, "list_development_certs", return_value=[self.a]), patch.object(p, "submit_development_csr", side_effect=DeveloperError(7460)), patch.object(p, "revoke_development_cert") as revoke, patch.object(c, "emit"):
                with self.assertRaises(BoundaryError):
                    c.retrieve(None, team, self.key, None, lambda _: "certificate-0")
            revoke.assert_not_called()

    def test_metadata_sanitized_names_dates_machine_terminal_and_bidi(self):
        cert = copy.copy(self.b)
        cert.name = "N\x1b[2J\n\u202e"
        cert.machine_name = "M\x07\x1b]0;pwn\x00\u200b\u200d\u034f\ufe0f"
        cert.creation_date = "D\x1b[3J\r\u2066"
        prompts = []
        with self.assertRaises(BoundaryError):
            c.choose_one([cert], lambda q: prompts.append(q) or "", TEAM)
        text = prompts[0].message + str(prompts[0].options)
        for char in ("\x1b", "\x07", "\u202e", "\u2066", "\r", "\x00", "\u200b", "\u200d", "\u034f", "\ufe0f"):
            self.assertNotIn(char, text)
        self.assertIn("N?", text)
        self.assertIn("D?", text)

    def test_arabic_unicode_names_preserved_and_bounded(self):
        cert = copy.copy(self.b)
        cert.name = "شهادة علاء"
        cert.machine_name = "آيفون علاء München 日本語"
        text = c.metadata(cert)
        self.assertIn(cert.name, text)
        self.assertIn(cert.machine_name, text)
        self.assertEqual(c.safe_text("آ" * 1000), "آ" * 160)
        self.assertEqual(c.safe_text("جهاز\u202e\u2066\x1b\x00"), "جهاز????")

    def test_missing_or_nonstring_metadata_safe(self):
        cert = copy.copy(self.b)
        cert.name = ["not a string"]; cert.machine_name = {}; cert.creation_date = object()
        self.assertIn("(unavailable)", c.metadata(cert))
        self.assertTrue(c.eligible(cert, TEAM))

    def test_revalidation_missing_changed_duplicate_or_mismatch_never_revokes(self):
        changed = copy.copy(self.b); changed.machine_name = "Changed"
        otherid = copy.copy(self.b); otherid.certificate_id = "other"
        forged = copy.copy(self.b); forged.cert_der = self.a.cert_der
        mismatch = make_cert(self.other, 0xBB, team="Z9Y8X7W6V5")
        for current in ([self.a], [self.a, changed], [self.a, otherid], [self.a, forged],
                        [self.a, self.b, self.b], [self.a, mismatch]):
            self.flow(lists=[[self.a, self.b], [self.a, self.b], current])
            self.assertIsInstance(self.error, BoundaryError)
            self.unchanged()

    def test_revalidation_network_failure_no_revoke(self):
        self.flow(lists=[[self.a, self.b], [self.a, self.b], TimeoutError()])
        self.assertIsInstance(self.error, TimeoutError); self.unchanged()

    def test_revoke_api_error_or_uncertain_outcome_no_new_csr(self):
        for error in (DeveloperError(77), TimeoutError(), ConnectionError()):
            self.flow(revoke_error=error)
            self.assertIs(self.error, error)
            self.revoke.assert_called_once_with(None, TEAM, "BB", selected=self.b, confirmed=True)
            self.assertEqual(self.submit.call_count, 1)
            self.assertEqual(self.listing.call_count, 3)
            chain = exception_chain(self.error)
            self.assertTrue(any(isinstance(e, DeveloperError) and e.code == 7460 for e in chain))
            self.assertIn("developer_code=7460", error_summary(self.error))

    def test_success_response_but_cert_still_listed_no_new_csr(self):
        self.flow(lists=[[self.a, self.b]] * 4)
        self.assertIsInstance(self.error, BoundaryError)
        self.assertEqual(self.submit.call_count, 1)
        self.revoke.assert_called_once()

    def test_verify_absence_network_failure_no_new_csr(self):
        self.flow(lists=[[self.a, self.b]] * 3 + [TimeoutError()])
        self.assertIsInstance(self.error, TimeoutError)
        self.assertEqual(self.submit.call_count, 1)
        self.revoke.assert_called_once()

    def test_second_csr_errors_no_loop_second_choice_or_revoke(self):
        for error in (DeveloperError(7460), DeveloperError(99), TimeoutError()):
            self.flow(errors=[DeveloperError(7460), error])
            self.assertIs(self.error, error)
            self.assertEqual(self.submit.call_count, 2)
            self.revoke.assert_called_once()
            self.assertEqual(len(self.prompts), 2)
            self.assertTrue(any(isinstance(e, DeveloperError) and e.code == 7460 for e in exception_chain(error)))

    def test_new_certificate_not_yet_listed_stops_no_retry(self):
        self.flow(lists=[[self.a, self.b]] * 3 + [[self.a], [self.a]])
        self.assertIsInstance(self.error, BoundaryError)
        self.assertEqual(self.submit.call_count, 2); self.revoke.assert_called_once()
        self.assertIn("developer_code=7460", error_summary(self.error))

    def test_readback_network_failure_retains7460_without_retry(self):
        self.flow(lists=[[self.a, self.b]] * 3 + [[self.a], TimeoutError()])
        self.assertIsInstance(self.error, TimeoutError)
        self.assertEqual(self.submit.call_count, 2); self.revoke.assert_called_once()
        self.assertIn("developer_code=7460", error_summary(self.error))

    def test_real_portal_parser_malformed_postrevoke_never_authorizes_new_csr(self):
        def portal_cert(cert):
            return {"certificateId": cert.certificate_id, "serialNumber": cert.serial_number,
                    "machineName": cert.machine_name, "certContent": cert.cert_der,
                    "creationDate": "2026-12-01", "name": cert.name}
        initial = {"certificates": [portal_cert(self.a), portal_cert(self.b)]}
        malformed = [{}, None, [], {"certificates": None}, {"certificates": ""},
                     {"certificates": {}}, {"certificates": [None]},
                     {"certificates": [{}]}, {"certificates": [{"serialNumber": "junk"}]}]
        for response in malformed:
            with self.subTest(response=response):
                class Portal:
                    def __init__(self):
                        self.calls = []; self.revoked = False
                    def get(inner, endpoint, body):
                        inner.calls.append((endpoint, body))
                        if endpoint == "listAllDevelopmentCerts":
                            return response if inner.revoked else initial
                        if endpoint == "submitDevelopmentCSR":
                            raise DeveloperError(7460)
                        if endpoint == "revokeDevelopmentCert":
                            inner.revoked = True
                            return {"resultCode": 0}
                        raise AssertionError("Unexpected API operation")
                portal = Portal()
                answers = iter(("certificate-1", "revoke-selected-certificate"))
                with patch.object(c, "emit"):
                    with self.assertRaises((BoundaryError, ValueError, TypeError)):
                        c.retrieve(portal, TEAM, self.key, None, lambda _: next(answers))
                endpoints = [entry[0] for entry in portal.calls]
                self.assertEqual(endpoints.count("submitDevelopmentCSR"), 1)
                self.assertEqual(endpoints.count("revokeDevelopmentCert"), 1)
                selected = next(body for endpoint, body in portal.calls if endpoint == "revokeDevelopmentCert")
                self.assertEqual(selected, {"teamId": TEAM.team_id, "serialNumber": "BB"})

    def test_final_gate_requires_explicit_named_confirmation(self):
        for selected,confirmed,serial in ((None,True,'BB'),(self.b,False,'BB'),(self.b,'yes','BB'),(self.b,True,'AA')):
            portal=Mock()
            with self.assertRaises(BoundaryError):
                p.revoke_development_cert(portal,TEAM,serial,selected=selected,confirmed=confirmed)
            portal.get.assert_not_called()

    def test_final_gate_rejects_nonselectable_forged_and_stale_rows(self):
        broken=copy.copy(self.b);broken.cert_der=b'bad'
        wrongserial=copy.copy(self.b);wrongserial.serial_number='AA'
        wrongteam=make_cert(self.other,0xBB,team='Z9Y8X7W6V5')
        missingou=make_cert(self.other,0xBB,team='')
        changed=copy.copy(self.b);changed.machine_name='Changed after consent'
        changedid=copy.copy(self.b);changedid.certificate_id='forged'
        for selected,current in ((broken,[broken]),(wrongserial,[wrongserial]),(wrongteam,[wrongteam]),(missingou,[missingou]),(self.b,[]),(self.b,[self.b,self.b]),(self.b,[changed]),(self.b,[changedid]),(self.b,[broken]),(self.b,[wrongteam])):
            portal=Mock()
            with patch.object(p,'list_development_certs',return_value=current):
                with self.assertRaises(BoundaryError):
                    p.revoke_development_cert(portal,TEAM,selected.serial_number,selected=selected,confirmed=True)
            portal.get.assert_not_called()

    def test_final_gate_fresh_read_failure_never_reaches_portal_revoke(self):
        portal=Mock()
        with patch.object(p,'list_development_certs',side_effect=TimeoutError()):
            with self.assertRaises(TimeoutError):
                p.revoke_development_cert(portal,TEAM,'BB',selected=self.b,confirmed=True)
        portal.get.assert_not_called()

    def test_final_gate_eligible_named_consent_fresh_read_then_one_revoke(self):
        portal=Mock();events=[]
        def listing(*args):events.append('fresh-list');return [self.a,self.b]
        portal.get.side_effect=lambda *args:events.append('revoke')
        with patch.object(p,'list_development_certs',side_effect=listing):
            p.revoke_development_cert(portal,TEAM,'BB',selected=self.b,confirmed=True)
        self.assertEqual(events,['fresh-list','revoke'])
        portal.get.assert_called_once_with('revokeDevelopmentCert',{'teamId':TEAM.team_id,'serialNumber':'BB'})

    def test_forged_selection_for_nonselectable_rows_with_real_confirm_never_revokes(self):
        broken=copy.copy(self.b);broken.cert_der=b'bad'
        missingou=make_cert(self.other,0xBB,team='')
        for items in ([broken],[missingou],[self.b,self.b]):
            self.flow(answers=('certificate-0','revoke-selected-certificate'),lists=[items,items])
            self.assertIsInstance(self.error,BoundaryError);self.unchanged()

    def test_last_boundary_catches_change_after_first_revalidation(self):
        changed=copy.copy(self.b);changed.machine_name='Changed at last boundary'
        portal=Mock()
        with patch.object(p,'list_development_certs',side_effect=[[self.a,self.b],[self.a,changed]]):
            first=c.revalidate_selected(portal,TEAM,self.b)
            with self.assertRaises(BoundaryError):
                p.revoke_development_cert(portal,TEAM,'BB',selected=first,confirmed=True)
        portal.get.assert_not_called()

    def test_list_bound(self):
        with patch.object(p, "list_development_certs", return_value=[self.a] * 101):
            with self.assertRaises(BoundaryError):
                c.certificates(None, TEAM)


class ConfirmationButtonsUI(unittest.TestCase):
    def prompt(self):
        return tui.Prompt("تحذير", kind="choice",
                          options=(("إلغاء العملية", ""), ("إلغاء هالشهادة", "revoke-selected-certificate")))

    def actual(self, keystrokes, timeout=.02):
        from prompt_toolkit.input.defaults import create_pipe_input
        from prompt_toolkit.output import DummyOutput
        original = tui.Form
        with create_pipe_input() as pipe:
            def factory(*args, **kwargs):
                return original(*args, input=pipe, output=DummyOutput(), **kwargs)
            if keystrokes:
                pipe.send_text(keystrokes)
            with patch.object(tui, "Form", side_effect=factory):
                return tui.text_prompt(self.prompt(), timeout=timeout)

    def test_initial_enter_is_cancel_not_revoke(self):
        self.assertEqual(self.actual("\r", timeout=2), "")

    def test_explicit_move_to_revoke_button_and_enter(self):
        self.assertEqual(self.actual("\t\r", timeout=2), "revoke-selected-certificate")

    def test_unanswered_timeout_is_cancel(self):
        self.assertEqual(self.actual(""), "")

    def test_installer_times_both_screens_with_safe_first_action(self):
        spec = importlib.util.spec_from_file_location("quota_app", ROOT / "app/run.py")
        app = importlib.util.module_from_spec(spec); spec.loader.exec_module(app)
        with patch.object(tui, "text_prompt", return_value="") as ui_prompt, patch.object(app, "choice_prompt", ui_prompt):
            app.timed_choice_prompt(self.prompt())
        ui_prompt.assert_called_once_with(self.prompt(), timeout=180)


if __name__ == "__main__":
    unittest.main()
