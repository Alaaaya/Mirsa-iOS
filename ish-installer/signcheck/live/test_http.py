import contextlib
"""Offline failures only. Never sends Apple auth or device traffic."""
import io, json, plistlib, tempfile, unittest, ssl, socket
from pathlib import Path
from unittest.mock import patch, MagicMock
from urllib.error import HTTPError, URLError
import run
from mirsa_ashell import net
from mirsa_ashell.grandslam import GrandSlam

SECRET='synthetic-password-token-123456'
def failure(url='https://gsa.apple.com/auth?token='+SECRET, status=403):
    return HTTPError(url,status,SECRET,{'Authorization':SECRET},io.BytesIO(SECRET.encode()))

class Tests(unittest.TestCase):
    def test_public_request_has_explicit_ua_and_single_attempt(self):
        op=MagicMock(); op.open.return_value.__enter__.return_value.read.return_value=b'{}'
        with patch.object(net,'build_opener',return_value=op):
            net.public_json(net.SERVERS_URL)
        req=op.open.call_args.args[0]
        self.assertEqual(req.get_header('User-agent'),net.PUBLIC_USER_AGENT)
        self.assertEqual(op.open.call_count,1)

    def test_explicit_apple_user_agent_unchanged(self):
        op=MagicMock();op.open.return_value.__enter__.return_value.read.return_value=b'{}'
        with patch.object(net,'build_opener',return_value=op):
            net.request('https://gsa.apple.com/auth',hosts={'gsa.apple.com'},headers={'User-Agent':'Apple-client'})
        self.assertEqual(op.open.call_args.args[0].get_header('User-agent'),'Apple-client')

    def test_http_stage_status_redaction_all_boundaries(self):
        for stage in net.STAGES:
            with self.subTest(stage=stage):
                op=MagicMock();op.open.side_effect=failure()
                with patch.object(net,'build_opener',return_value=op):
                    try:
                        with net.diagnostic_stage(stage):
                            net.request('https://gsa.apple.com/auth?secret='+SECRET,hosts={'gsa.apple.com'},data=SECRET.encode(),headers={'Authorization':SECRET})
                    except HTTPError as exc:
                        summary=net.error_summary(exc)
                # local-signing always names a fixed class and reason code.
                extra=' local_class=HTTPError reason=unexpected' if stage=='local-signing' else ''
                self.assertEqual(summary,'stage='+stage+extra+' HTTP=403 endpoint=gsa.apple.com/auth')
                self.assertNotIn(SECRET,summary)
                self.assertEqual(op.open.call_count,1)

    def test_bag_lookup_is_not_account_auth(self):
        op=MagicMock();op.open.side_effect=failure()
        with patch.object(net,'build_opener',return_value=op):
            try:
                with net.diagnostic_stage('anisette-provisioning'):
                    GrandSlam().fetch_url_bag()
            except HTTPError as exc: summary=net.error_summary(exc)
        self.assertEqual(summary,'stage=apple-service-lookup HTTP=403 endpoint=gsa.apple.com/grandslam/GsService2/lookup')

    def test_wrapped_429_does_not_retry_and_keeps_details(self):
        op=MagicMock();op.open.side_effect=failure(status=429)
        with patch.object(net,'build_opener',return_value=op):
            try:
                with net.diagnostic_stage('apple-account-auth'):
                    run.NoRetryGrandSlam().plist_request('https://gsa.apple.com/auth',{'password':SECRET})
            except run.BoundaryError as exc: summary=net.error_summary(exc)
        self.assertEqual(summary,'stage=apple-account-auth HTTP=429 endpoint=gsa.apple.com/auth')
        self.assertEqual(op.open.call_count,1)

    def test_untrusted_paths_userinfo_and_errors_redacted(self):
        for url in ['https://gsa.apple.com/'+SECRET,'https://gsa.apple.com/%0a'+SECRET]:
            self.assertEqual(net.safe_endpoint(url),'gsa.apple.com/[path-redacted]')
        self.assertEqual(net.safe_endpoint('https://'+SECRET+'@gsa.apple.com/auth'),'[endpoint-redacted]')
        self.assertNotIn(SECRET,net.error_summary(RuntimeError(SECRET)))
        self.assertEqual(net.safe_endpoint('https://gsa.apple.com/auth?'+SECRET+'#'+SECRET),'gsa.apple.com/auth')

    def test_non_http_stage_and_no_secret_message(self):
        try:
            with net.diagnostic_stage('anisette-provisioning'):
                raise RuntimeError(SECRET)
        except RuntimeError as exc: summary=net.error_summary(exc)
        self.assertEqual(summary,'stage=anisette-provisioning')

    def test_prelogin_catalog_failure_no_marker_no_credentials_no_account(self):
        with tempfile.TemporaryDirectory() as d:
            def device(args,**kw):
                Path(args[-1]).write_bytes(plistlib.dumps({'udid':'A'*40}))
            with patch.object(Path,'home',return_value=Path(d)), patch.object(run.sys.stdin,'isatty',return_value=True), patch.object(run.subprocess,'run',side_effect=device), patch.object(run,'servers',side_effect=failure()), patch('builtins.input') as prompt, patch.object(run,'password_prompt') as password, patch.object(run,'AppleAccount') as account:
                with self.assertRaises(HTTPError) as e:run.main()
                self.assertEqual(net.error_summary(e.exception),'stage=anisette-catalog HTTP=403')
                prompt.assert_not_called();password.assert_not_called();account.assert_not_called()
            self.assertFalse((Path(d)/'.mirsa/signcheck/apple-login-attempted').exists())

    def test_existing_marker_never_reset_or_bypassed(self):
        with tempfile.TemporaryDirectory() as d:
            private=Path(d)/'.mirsa/signcheck';private.mkdir(parents=True,mode=0o700)
            marker=private/'apple-login-attempted';marker.write_bytes(b'consumed')
            def device(args,**kw):Path(args[-1]).write_bytes(plistlib.dumps({'udid':'A'*40}))
            with patch.object(Path,'home',return_value=Path(d)), patch.object(run.sys.stdin,'isatty',return_value=True), patch.object(run.subprocess,'run',side_effect=device), patch.object(run,'servers') as catalog,patch.object(run,'AppleAccount') as account:
                with self.assertRaises(run.BoundaryError):run.main()
                catalog.assert_not_called();account.assert_not_called()
            self.assertEqual(marker.read_bytes(),b'consumed')

class LookupTests(unittest.TestCase):
    def test_wrapped_unannotated_http_status_is_preserved(self):
        try:
            try:
                raise failure(status=503)
            except HTTPError as e:
                raise RuntimeError(SECRET) from e
        except RuntimeError as e:
            self.assertEqual(net.error_summary(e), 'stage=startup HTTP=503')

    def test_transport_types_no_messages_even_when_wrapped(self):
        cert=ssl.SSLCertVerificationError(1, SECRET); cert.verify_code=19
        for reason, expected in [(cert,'tls-certificate-verification verify_code=19'),
                (ssl.SSLError(SECRET),'tls-handshake'), (TimeoutError(SECRET),'timeout'),
                (socket.gaierror(-2,SECRET),'dns'), (ConnectionRefusedError(SECRET),'connection'),
                (SECRET,'url-transport')]:
            op=MagicMock();op.open.side_effect=URLError(reason)
            with patch.object(net,'build_opener',return_value=op):
                try:
                    with net.diagnostic_stage('apple-service-lookup'):
                        net.request(GrandSlamURL,hosts={'gsa.apple.com'})
                except URLError as e:
                    wrapped=RuntimeError(SECRET);wrapped.__cause__=e
                    summary=net.error_summary(wrapped)
            self.assertEqual(summary,'stage=apple-service-lookup HTTP=unavailable transport='+expected+' endpoint=gsa.apple.com/grandslam/GsService2/lookup')
            self.assertNotIn(SECRET,summary)
            self.assertEqual(op.open.call_count,1)

    def test_root_scoped_to_gsa_and_validation_remains_enabled(self):
        for host in ('gsa.apple.com','servers.sidestore.io','example.com'):
            with patch.object(net.ssl,'create_default_context') as create:
                c=net.tls_context(host)
                self.assertEqual(create.call_count,1)
                self.assertEqual(c.load_verify_locations.call_count, int(host=='gsa.apple.com'))
        c=net.tls_context('gsa.apple.com')
        self.assertTrue(c.check_hostname)
        self.assertEqual(c.verify_mode,ssl.CERT_REQUIRED)
        import hashlib
        der=ssl.PEM_cert_to_DER_cert(Path('vendor/mirsa_ashell/apple-root-ca.pem').read_text())
        self.assertEqual(hashlib.sha256(der).hexdigest(),'b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024')

    def test_lookup_still_same_get_no_credentials_or_body(self):
        op=MagicMock();op.open.return_value.__enter__.return_value.read.return_value=plistlib.dumps({'urls':{'gsService':'https://gsa.apple.com/grandslam/GsService2'}})
        with patch.object(net,'build_opener',return_value=op):
            GrandSlam(client_info='public-info',user_agent='public-client').fetch_url_bag()
        req=op.open.call_args.args[0]
        self.assertEqual(req.get_method(),'GET');self.assertIsNone(req.data)
        self.assertEqual(req.get_header('X-mme-client-info'),'public-info')
        self.assertEqual(req.get_header('User-agent'),'public-client')
        self.assertEqual(op.open.call_count,1)

    def test_disclosure_auto_continues_then_single_auth_failure_consumes_marker(self):
        with tempfile.TemporaryDirectory() as d:
            def device(args,**kw):Path(args[-1]).write_bytes(plistlib.dumps({'udid':'A'*40}))
            provider=MagicMock();provider.get_client_info.return_value={'client_info':'public','user_agent':'public'}
            provider.state.is_provisioned.return_value=True
            with patch.object(Path,'home',return_value=Path(d)), patch.object(run.sys.stdin,'isatty',return_value=True), patch.object(run.subprocess,'run',side_effect=device), patch.object(run,'servers',return_value=[{'url':'https://example.com','kind':2}]), patch.object(run,'NoResyncProvider',return_value=provider), patch('builtins.input',return_value='') as prompt, patch.object(run,'credential_form',return_value=('synthetic@example.invalid',SECRET)) as form,patch.object(run,'AppleAccount') as account, patch.object(run,'login_once',side_effect=RuntimeError(SECRET)) as login:
                with self.assertRaises(RuntimeError):run.main()
                prompt.assert_not_called();form.assert_called_once()

                self.assertEqual(login.call_count,1);account.return_value.drop.assert_called_once()
            marker=Path(d)/'.mirsa/signcheck/apple-login-attempted'
            self.assertTrue(marker.exists())
            self.assertNotIn(SECRET,marker.read_text())

    def test_cancel_at_credentials_before_attempt_does_not_consume_marker(self):
        with tempfile.TemporaryDirectory() as d:
            def device(args,**kw):Path(args[-1]).write_bytes(plistlib.dumps({'udid':'A'*40}))
            provider=MagicMock();provider.get_client_info.return_value={}
            provider.state.is_provisioned.return_value=True
            output=io.StringIO()
            with patch.object(Path,'home',return_value=Path(d)), patch.object(run.sys.stdin,'isatty',return_value=True),patch.object(run.subprocess,'run',side_effect=device), patch.object(run,'servers',return_value=[{'url':'https://example.com','kind':2}]), patch('builtins.input',side_effect=AssertionError('No disclosure pause')) as pause,patch.object(run,'NoResyncProvider',return_value=provider),patch.object(run,'credential_form',side_effect=KeyboardInterrupt),patch.object(run,'AppleAccount') as account,contextlib.redirect_stdout(output):
                with self.assertRaises(KeyboardInterrupt):run.main()
                pause.assert_not_called();account.assert_not_called()
            text=output.getvalue()
            self.assertIn('External attestation service',text)
            self.assertIn('https://example.com',text)
            self.assertIn('not your password, token or verification code.',' '.join(text.split()))
            self.assertNotIn('Press Enter',text)
            self.assertFalse((Path(d)/'.mirsa/signcheck/apple-login-attempted').exists())

GrandSlamURL='https://gsa.apple.com/grandslam/GsService2/lookup'

if __name__=='__main__':unittest.main()
