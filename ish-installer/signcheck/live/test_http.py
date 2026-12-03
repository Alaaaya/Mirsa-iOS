"""Offline failures only. Never sends Apple auth or device traffic."""
import io, json, plistlib, tempfile, unittest
from pathlib import Path
from unittest.mock import patch, MagicMock
from urllib.error import HTTPError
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
                self.assertEqual(summary,'stage='+stage+' HTTP=403 endpoint=gsa.apple.com/auth')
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
                self.assertEqual(net.error_summary(e.exception),'stage=anisette-catalog')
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

if __name__=='__main__':unittest.main()
