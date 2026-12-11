"""Offline integration of bounded service preparation with the existing app flow."""
import unittest
from unittest.mock import patch
import test_app_ashell as app_tests
app = app_tests.app
from anisette_failover import AnisetteUnavailable

class FailoverWiringTests(unittest.TestCase):
    def test_success_keeps_existing_factories_and_single_account_attempt(self):
        with patch.object(app, 'prepare_provider', wraps=app.prepare_provider) as prepare:
            result,calls,_,_,account=app_tests.AppWiring().flow()
        self.assertIsNone(result[1])
        prepare.assert_called_once()
        kw=prepare.call_args.kwargs
        self.assertIs(kw['storage_factory'],app.DirectoryKV)
        self.assertEqual(calls.count('login'),1)
        self.assertEqual(calls.count('install'),1)
        account.drop.assert_called_once()

    def test_exhaustion_stops_before_account_or_attempt_marker(self):
        failure=AnisetteUnavailable((('https://ani.sidestore.io','network timeout'),))
        with patch.object(app,'prepare_provider',side_effect=failure) as prepare:
            result,calls,_,transport,account=app_tests.AppWiring().flow()
        prepare.assert_called_once()
        self.assertIsNotNone(result[1])
        self.assertNotIn('login',calls)
        self.assertNotIn('sign',calls)
        transport.install.assert_not_called()
        account.get_app_token.assert_not_called()
        self.assertFalse(any('apple-login-' in p for p in result[2]))

    def test_security_failure_is_not_swallowed_or_retried(self):
        with patch.object(app,'prepare_provider',side_effect=app.BoundaryError('invalid security response')) as prepare:
            result,calls,*_=app_tests.AppWiring().flow()
        prepare.assert_called_once()
        self.assertIsNotNone(result[1])
        self.assertNotIn('login',calls)
        self.assertNotIn('install',calls)

if __name__=='__main__': unittest.main()
