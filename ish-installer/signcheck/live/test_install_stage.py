"""Install stage: cleanup-after-confirm warning, AFC detail, live helper streaming,
session handoff gating, atomic session file, preserved keychain identity, step UI."""
import contextlib
import copy
import io
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import run
import mirsa_progress as ui
from mirsa_ashell import install_diagnostics as diag, installer_report, net, update
from wcwidth import wcswidth

CONFIRMED = diag.CONFIRMED_LINES['update']
CLEANUP = 'MIRSA_INSTALL_V1 substage=afc-cleanup class=OperationError protocol=none'
AFC = 'MIRSA_AFC_V1 substage=afc-cleanup code=8 name=ObjectNotFound path=PublicStaging/MirsaSigncheck-0123456789abcdef.ipa'
COMMIT = 'a' * 40
TEAM = 'A1B2C3D4E5'
ANSI = re.compile(r'\x1b\[[0-9;?]*[A-Za-z]')


def plain(text):
    return ANSI.sub('', text)


class CleanupAfterConfirm(unittest.TestCase):
    def test_shipped_helper_cleanup_failure_after_confirm_is_success(self):
        # wifi-25: installed and confirmed, then removing PublicStaging failed.
        for stderr, reason in ((CLEANUP + '\nArabic noise\n', 'after-confirm'),
                               (CLEANUP + '\n' + AFC + '\n', 'already-removed')):
            self.assertEqual(diag.cleanup_warning(1, 'x\n' + CONFIRMED + '\n', stderr, 'update'), reason)

    def test_cleanup_failure_without_confirmation_is_still_failure(self):
        self.assertIsNone(diag.cleanup_warning(1, 'Installing verified Mirsa update. No uninstall; iOS decides compatibility.\n', CLEANUP, 'update'))
        self.assertIsNone(diag.cleanup_warning(1, CONFIRMED + '\n' + CONFIRMED + '\n', CLEANUP, 'update'))
        self.assertIsNone(diag.cleanup_warning(1, CONFIRMED, 'MIRSA_INSTALL_V1 substage=install-confirm class=IncompleteInstall protocol=none', 'update'))
        self.assertIsNone(diag.cleanup_warning(1, CONFIRMED, 'MIRSA_INSTALL_V1 substage=afc-write class=OperationError protocol=none', 'update'))
        self.assertIsNone(diag.cleanup_warning(1, CONFIRMED, CLEANUP + '\n' + CLEANUP, 'update'))
        self.assertIsNone(diag.cleanup_warning(1, CONFIRMED, CLEANUP, 'unknown-mode'))

    def test_newer_helper_exit_zero_warning(self):
        warn = 'MIRSA_INSTALL_WARN_V1 substage=afc-cleanup class=OperationError reason=already-removed'
        self.assertEqual(diag.cleanup_warning(0, CONFIRMED, warn + '\n' + AFC, 'update'), 'already-removed')
        self.assertIsNone(diag.cleanup_warning(0, CONFIRMED, '', 'update'))
        self.assertIsNone(diag.cleanup_warning(0, '', warn, 'update'))

    def test_device_command_returns_warning_instead_of_raising(self):
        error = subprocess.CalledProcessError(1, ['helper'], output='Installing verified Mirsa update. No uninstall; iOS decides compatibility.\n' + CONFIRMED + '\n', stderr=CLEANUP + '\n' + AFC + '\n')
        with patch.object(run.subprocess, 'run', side_effect=error), patch.object(run, 'progress') as out:
            result = run.device_command(['helper', '--install-mirsa-update', 'ipa', 'snap'])
        self.assertIsInstance(result, run.NativeResult)
        self.assertEqual(result.cleanup_warning, 'already-removed')
        self.assertEqual(result.afc, (('afc-cleanup', 8, 'ObjectNotFound', 'PublicStaging/MirsaSigncheck-0123456789abcdef.ipa'),))
        self.assertIn('Mirsa installation completed. Device launch is not tested.', [c.args[0] for c in out.call_args_list])

    def test_real_failures_still_raise_with_afc_cause(self):
        stderr = ('MIRSA_INSTALL_V1 substage=afc-write class=OperationError protocol=none\n'
                  'MIRSA_AFC_V1 substage=afc-write code=18 name=NoSpaceLeft path=PublicStaging/MirsaSigncheck-0123456789abcdef.ipa\n')
        with patch.object(run.subprocess, 'run', side_effect=subprocess.CalledProcessError(1, ['h'], output='', stderr=stderr)):
            with self.assertRaises(diag.InstallError) as e:
                run.device_command(['helper', '--install-mirsa-update', 'ipa', 'snap'])
        summary = net.error_summary(e.exception)
        self.assertEqual(summary, 'stage=device-install substage=afc-write local_class=OperationError protocol_error=none '
                                  'afc_code=18 afc_name=NoSpaceLeft afc_path=PublicStaging/MirsaSigncheck-0123456789abcdef.ipa')
        self.assertEqual(installer_report.build_payload(summary, COMMIT)['afc_path'], 'staging-ipa')

    def test_afc_detail_is_fixed_vocabulary_only(self):
        for line in ('MIRSA_AFC_V1 substage=afc-write code=18 name=Secret path=PublicStaging/MirsaSigncheck-0123456789abcdef.ipa',
                     'MIRSA_AFC_V1 substage=afc-write code=18 name=NoSpaceLeft path=/private/var/mobile/token',
                     'MIRSA_AFC_V1 substage=afc-write code=999 name=NoSpaceLeft path=redacted',
                     'MIRSA_AFC_V1 substage=private code=1 name=UnknownError path=redacted'):
            self.assertEqual(diag.afc_details(line), [])
        old = diag.from_stderr('MIRSA_INSTALL_V1 substage=afc-cleanup class=OperationError protocol=none')
        self.assertTrue(diag.summary(old).endswith(' afc_code=unreported'))


class ReportVocabulary(unittest.TestCase):
    def test_afc_fields_forwarded_as_fixed_classes(self):
        s = 'stage=device-install substage=afc-cleanup local_class=OperationError protocol_error=none afc_code=8 afc_name=ObjectNotFound afc_path=PublicStaging/MirsaSigncheck-0123456789abcdef.ipa'
        payload = installer_report.build_payload(s, COMMIT)
        self.assertEqual((payload['afc_code'], payload['afc_name'], payload['afc_path']), ('8', 'ObjectNotFound', 'staging-ipa'))
        self.assertNotIn('0123456789abcdef', str(payload))
        handoff = installer_report.build_payload('stage=session-handoff substage=handoff-vend local_class=OperationError afc_code=unreported', COMMIT)
        self.assertEqual(handoff, {'installer_commit': COMMIT, 'stage': 'session-handoff', 'substage': 'handoff-vend',
                                   'local_class': 'OperationError', 'afc_code': 'unreported'})
        for bad in (s.replace('ObjectNotFound', 'Private'), s.replace('afc_code=8', 'afc_code=8 afc_code=9'),
                    s + ' afc_path=x', s.replace('PublicStaging/MirsaSigncheck-0123456789abcdef.ipa', '/etc/passwd')):
            self.assertIsNone(installer_report.build_payload(bad, COMMIT))
        # AFC keys never attach to other stages.
        self.assertNotIn('afc_code', installer_report.build_payload('stage=local-signing afc_code=unreported', COMMIT) or {})

    def test_switch_drops_afc_keys_only(self):
        s = 'stage=device-install substage=afc-cleanup local_class=OperationError afc_code=unreported'
        with patch.object(installer_report, 'FORWARD_AFC_FIELDS', False):
            self.assertEqual(installer_report.build_payload(s, COMMIT),
                             {'installer_commit': COMMIT, 'stage': 'device-install', 'substage': 'afc-cleanup', 'local_class': 'OperationError'})


FAKE_HELPER = r'''import sys,time
mode=sys.argv[1]
def out(s):sys.stdout.write(s+"\n");sys.stdout.flush()
def err(s):sys.stderr.write(s+"\n");sys.stderr.flush()
if mode=='--install-mirsa-update':
    for i,p in enumerate((0,50,100)):
        out("MIRSA_PROGRESS_V1 phase=upload percent=%d chunk=%d/2 bytes=%d/100"%(p,i,p));time.sleep(.15)
    out("Installing verified Mirsa update. No uninstall; iOS decides compatibility.")
    out("MIRSA_PROGRESS_V1 phase=install percent=40 status=VerifyingApplication");time.sleep(.15)
    out("Mirsa installation completed and identity was found. Device launch is not tested.")
    if '--handoff' in sys.argv:out("MIRSA_HANDOFF_V1 result=ok")
    err("MIRSA_INSTALL_V1 substage=afc-cleanup class=OperationError protocol=none")
    sys.exit(1)
if mode=='--install-test':
    sys.stdout.write("partial-no-newline");sys.stdout.flush();time.sleep(5)
'''


class LiveStreaming(unittest.TestCase):
    def helper(self, d):
        path = Path(d) / 'helper.py'
        path.write_text(FAKE_HELPER)
        return [sys.executable, str(path)]

    def test_lines_arrive_before_the_helper_exits(self):
        with tempfile.TemporaryDirectory() as d:
            seen = []
            started = time.monotonic()
            result = run.stream_helper(self.helper(d) + ['--install-mirsa-update'], lambda n, l: seen.append((time.monotonic() - started, n, l)))
            ended = time.monotonic() - started
        self.assertEqual(result.returncode, 1)
        first = next(t for t, _, line in seen if line.startswith('MIRSA_PROGRESS_V1 phase=upload percent=0'))
        self.assertLess(first, ended - 0.3)  # streamed live, not collected at exit
        self.assertIn(('stderr', CLEANUP), [(n, l) for _, n, l in seen])
        self.assertIn(CONFIRMED, result.stdout.splitlines())

    def test_deadline_kills_and_reports_timeout_without_signals(self):
        with tempfile.TemporaryDirectory() as d:
            started = time.monotonic()
            with self.assertRaises(subprocess.TimeoutExpired):
                run.stream_helper(self.helper(d) + ['--install-test'], lambda *a: None, timeout=1)
            self.assertLess(time.monotonic() - started, 4)

    def test_device_command_streams_real_child_and_keeps_installed_success(self):
        with tempfile.TemporaryDirectory() as d:
            # A real executable child exercises the production (unpatched) path.
            script = Path(d) / 'helper'
            script.write_text('#!' + sys.executable + '\n' + FAKE_HELPER)
            script.chmod(0o700)
            out = io.StringIO()
            with patch('sys.stdout', out):
                result = run.device_command([str(script), '--install-mirsa-update', 'ipa', 'snap', '--handoff', 'session'])
        self.assertEqual((result.cleanup_warning, result.handoff), ('after-confirm', ('ok',)))
        text = out.getvalue()
        self.assertIn('Upload: 0% (chunk 0/2, 0.0 of 0.0 MB).', text)
        self.assertIn('Upload: 100% (chunk 2/2', text)
        self.assertIn('Installing: 40% (Verifying application).', text)
        self.assertNotIn('MIRSA_', text)

    def test_progress_grammar_is_strict(self):
        self.assertEqual(diag.progress_event('MIRSA_PROGRESS_V1 phase=install status=Other'), ('install', None, 'Other'))
        for bad in ('MIRSA_PROGRESS_V1 phase=upload percent=101 chunk=1/1 bytes=1/1',
                    'MIRSA_PROGRESS_V1 phase=upload percent=5 chunk=3/2 bytes=1/1',
                    'MIRSA_PROGRESS_V1 phase=install percent=5 status=/private/token',
                    'MIRSA_PROGRESS_V1 phase=install status=Complete extra'):
            self.assertIsNone(diag.progress_event(bad))


class HandoffGate(unittest.TestCase):
    def test_shipped_helper_and_mirsa_build_do_not_support_handoff_yet(self):
        self.assertNotIn('handoff', run.helper_capabilities(run.ROOT / 'mirsa-test-install-i386'))
        ipa = run.ROOT / 'mirsa-update-unsigned.ipa'
        if ipa.exists():
            self.assertFalse(run.mirsa_consumes_handoff(ipa))
            self.assertFalse(run.handoff_supported(run.ROOT / 'mirsa-test-install-i386', ipa))

    def test_capability_marker_parsing(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'bin'
            path.write_bytes(b'\x00junkMIRSA_HELPER_CAPS_V1 progress afc-detail cleanup-warning handoff;more')
            self.assertEqual(run.helper_capabilities(path), {'progress', 'afc-detail', 'cleanup-warning', 'handoff'})
            path.write_bytes(b'MIRSA_HELPER_CAPS_V1 handoff')  # no terminator
            self.assertEqual(run.helper_capabilities(path), frozenset())

    def test_skipped_handoff_keeps_private_file(self):
        with tempfile.TemporaryDirectory() as d:
            session = Path(d) / 'session-for-mirsa.plist'
            session.write_bytes(b'x')
            with patch.object(run, 'progress') as out:
                run.finish_handoff(run.NativeResult(), False, session)
            self.assertTrue(session.exists())
            self.assertEqual(out.call_args.args[0], run.HANDOFF_SKIPPED)

    def test_successful_handoff_deletes_local_copy(self):
        with tempfile.TemporaryDirectory() as d:
            session = Path(d) / 'session-for-mirsa.plist'
            session.write_bytes(b'x')
            with patch.object(run, 'progress'):
                run.finish_handoff(run.NativeResult(handoff=('ok',)), True, session)
            self.assertFalse(session.exists())

    def test_failed_handoff_reports_once_and_keeps_file(self):
        with tempfile.TemporaryDirectory() as d:
            session = Path(d) / 'session-for-mirsa.plist'
            session.write_bytes(b'x')
            with patch.object(run, 'progress'), patch('mirsa_ashell.installer_report.report_once') as report:
                run.finish_handoff(run.NativeResult(handoff=('failed', 'handoff-vend', 'OperationError')), True, session)
            self.assertTrue(session.exists())
            self.assertEqual(report.call_args.args[0], 'stage=session-handoff substage=handoff-vend local_class=OperationError')

    def test_session_payload_has_no_password_and_fixed_keys(self):
        import datetime
        now = datetime.datetime(2026, 12, 4, 2, 0, 0, tzinfo=datetime.timezone.utc)
        data = plistlib.loads(run.session_payload('a@example.invalid', {'adsid': 'x'}, b'cert', TEAM, 'com.alaa.mirsa', now))
        self.assertEqual(set(data), {'schema', 'email', 'spd', 'certificate', 'team', 'bundle', 'created_at'})
        self.assertEqual((data['schema'], data['team'], data['bundle']), (1, TEAM, 'com.alaa.mirsa'))
        self.assertEqual(data['created_at'], datetime.datetime(2026, 12, 4, 2, 0, 0))


def installed(team=TEAM, keychain=None, groups=None):
    ent = {'application-identifier': team + '.com.alaa.mirsa', update.TEAM_KEY: team}
    if keychain is not None:
        ent[update.KEYCHAIN] = keychain
    if groups is not None:
        ent[update.GROUP] = groups
    return {'udid': '00008110-0011223344556677', 'catalog_complete': True,
            'apps': {'com.alaa.mirsa': {'CFBundleIdentifier': 'com.alaa.mirsa', 'Entitlements': ent}}}


class PreservedIdentity(unittest.TestCase):
    def plan(self, snapshot, team=TEAM):
        plan = update.plan(snapshot)
        update.selected_team(plan, team)
        return plan

    def test_installed_wildcard_keychain_and_groups_copied_exactly(self):
        plan = self.plan(installed(keychain=[TEAM + '.*', TEAM + '.com.alaa.shared'], groups=['group.com.alaa.mirsa']))
        ent = plan['components']['com.alaa.mirsa']['entitlements']
        self.assertEqual(ent[update.KEYCHAIN], [TEAM + '.*', TEAM + '.com.alaa.shared'])  # order kept: first is default
        self.assertEqual(ent['application-identifier'], TEAM + '.com.alaa.mirsa')
        rows = {(r, k): s for r, k, s in update.identity_report(plan)}
        self.assertEqual(rows[('main', update.KEYCHAIN)], 'same')
        self.assertEqual(rows[('main', 'application-identifier')], 'same')
        self.assertEqual(update.profile_bundle(plan, 'com.alaa.mirsa'), 'com.alaa.mirsa')
        allowed = {update.TEAM_KEY: TEAM, 'application-identifier': TEAM + '.com.alaa.mirsa', 'get-task-allow': True,
                   update.KEYCHAIN: [TEAM + '.*'], update.GROUP: ['group.com.alaa.mirsa']}
        self.assertEqual(update.requested(plan, 'com.alaa.mirsa', allowed)[update.KEYCHAIN], [TEAM + '.*', TEAM + '.com.alaa.shared'])

    def test_profile_that_disallows_installed_group_falls_back_and_notes(self):
        plan = self.plan(installed(keychain=[TEAM + '.*'], groups=['group.other.app']))
        allowed = {update.TEAM_KEY: TEAM, 'application-identifier': TEAM + '.com.alaa.mirsa', 'get-task-allow': True,
                   update.KEYCHAIN: [TEAM + '.*'], update.GROUP: ['group.com.alaa.mirsa']}
        ent = update.requested(plan, 'com.alaa.mirsa', allowed)
        self.assertEqual(ent[update.GROUP], ['group.com.alaa.mirsa'])
        self.assertEqual(plan['components']['com.alaa.mirsa']['identity_notes'], [update.GROUP])
        self.assertEqual(update.profile_bundle(plan, 'com.alaa.mirsa'), 'com.alaa.mirsa')

    def test_other_team_never_copies_and_says_so(self):
        plan = self.plan(installed(team='Z9Y8X7W6V5', keychain=['Z9Y8X7W6V5.*']))
        ent = plan['components']['com.alaa.mirsa']['entitlements']
        self.assertEqual(ent[update.KEYCHAIN], [TEAM + '.com.alaa.mirsa'])
        self.assertEqual({s for r, k, s in update.identity_report(plan) if r == 'main'}, {'team-differs'})
        with patch.object(run, 'progress') as out:
            run.report_identity(plan)
        text = out.call_args.args[0]
        self.assertIn('team-prefixed', text)
        self.assertIn('can never read the old saved sign-in', text)
        self.assertNotIn('Z9Y8X7W6V5', text)

    def test_shipped_helper_snapshot_without_groups_is_reported_not_guessed(self):
        plan = self.plan(installed())
        self.assertEqual(plan['components']['com.alaa.mirsa']['entitlements'][update.KEYCHAIN], [TEAM + '.com.alaa.mirsa'])
        rows = {k: s for r, k, s in update.identity_report(plan) if r == 'main'}
        self.assertEqual(rows[update.KEYCHAIN], 'not-reported')
        with patch.object(run, 'progress') as out:
            run.report_identity(plan)
        self.assertTrue(any('did not report the installed keychain groups' in c.args[0] for c in out.call_args_list))

    def test_tampered_entitlements_rejected(self):
        plan = self.plan(installed(keychain=[TEAM + '.*']))
        c = plan['components']['com.alaa.mirsa']
        for bad in ([TEAM + '.evil'], ['Z9Y8X7W6V5.*']):
            c['entitlements'] = dict(c['entitlements'], **{update.KEYCHAIN: bad})
            with self.assertRaises(Exception):
                update.profile_bundle(plan, 'com.alaa.mirsa')
        for value in (['B2C3D4E5F6.*'], ['../x'], [TEAM + '.a b'], 'string', [TEAM + '.*'] * 2):
            self.assertIsNone(update._installed_list({update.TEAM_KEY: TEAM, update.KEYCHAIN: value}, update.KEYCHAIN, TEAM))


class Clock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


class Size:
    def __init__(self, columns, lines=40):
        self.columns, self.lines = columns, lines


class StepUI(unittest.TestCase):
    def board(self, cols=50, rows=40, unicode=True, mode='256', arabic=False):
        out = io.StringIO()
        clock = Clock()
        board = ui.Dashboard(out=out, commit='e1bd37a6', clock=clock, mode=mode, unicode=unicode,
                             size=lambda: Size(cols, rows), arabic=arabic)
        return board, out, clock

    def test_running_frame_matches_mockup_elements(self):
        board, out, clock = self.board()
        board.start()
        for key, secs in (('device', 3), ('signin', 14), ('certificate', 4), ('appid', 6), ('profiles', 1), ('signing', 251)):
            board.begin(key)
            clock.now += secs
        board.set_suffix('signing', '3/3 bundles')
        board.begin('upload')
        clock.now += 108
        board.progress(.62, 'chunk 87/140 · 20.6 / 33.2 MB')
        frame = plain('\n'.join(board.box()))
        self.assertIn('✓ Device & pairing', frame)
        self.assertIn('4m11s', frame)
        self.assertIn('● Uploading to iPhone', frame)
        self.assertIn('62%', frame)
        self.assertIn('1m48s', frame)
        self.assertIn('chunk 87/140 · 20.6 / 33.2 MB', frame)
        self.assertIn('○ Installing', frame)
        self.assertNotIn('Staging cleanup', frame)  # hidden unless it happens
        self.assertIn('Overall', frame)
        for line in frame.splitlines():
            self.assertLessEqual(wcswidth(line), 49, line)
        self.assertIn('\x1b[38;5;135m', '\n'.join(board.box()))  # purple bar/marks
        self.assertIn('Mirsa installer · e1bd37a6', plain(out.getvalue()))
        self.assertFalse(any('\u0600' <= c <= '\u06ff' for c in out.getvalue()))  # Arabic only when opted in

    def test_finished_frame_warning_failure_and_detail_lines(self):
        board, out, clock = self.board(cols=64)
        for key in ('device', 'signin', 'signing', 'upload', 'install'):
            board.begin(key)
            clock.now += 10
        board.end('install')
        board.end('cleanup', 'warn', details=['afc_code=8 ObjectNotFound', 'path=PublicStaging/MirsaSigncheck-0123456789abcdef.ipa'], status_text='warn')
        board.end('handoff', 'failed', details=['handoff-vend OperationError', 'afc_code=unreported'], status_text='failed')
        frame = plain('\n'.join(board.box()))
        self.assertIn('! Staging cleanup', frame)
        self.assertIn('✗ Session handoff', frame)
        self.assertIn('afc_code=8 ObjectNotFound', frame)
        self.assertIn('100%', frame)
        rendered = '\n'.join(board.box())
        self.assertIn('\x1b[38;5;220m', rendered)  # yellow warning
        self.assertIn('\x1b[1;38;5;203m', rendered)  # red failure mark

    def test_ascii_and_no_colour_fallbacks(self):
        board, out, clock = self.board(unicode=False, mode='mono')
        board.start()
        board.begin('device')
        text = out.getvalue()
        self.assertTrue(all(ord(c) < 128 for c in plain(text)), text)
        self.assertNotIn('\x1b[38', text)
        self.assertIn('|_|  |_|___|', text)
        board16, _, _ = self.board(mode='16')
        board16.begin('device')
        self.assertIn('\x1b[1;95m', '\n'.join(board16.box()))
        boardtc, _, _ = self.board(mode='true')
        boardtc.begin('device')
        self.assertIn('\x1b[1;38;2;168;110;255m', '\n'.join(boardtc.box()))

    def test_redraw_moves_cursor_up_exactly_and_never_exceeds_screen(self):
        board, out, clock = self.board(rows=12)
        board.start()
        for key in ('device', 'signin', 'certificate', 'appid', 'profiles', 'signing'):
            board.begin(key)
        moves = re.findall(r'\x1b\[(\d+)A', out.getvalue())
        self.assertTrue(moves)
        self.assertTrue(all(int(m) <= 10 for m in moves), moves)
        self.assertLessEqual(board.drawn, 10)

    def test_disclosure_lines_stay_above_the_box(self):
        board, out, clock = self.board()
        board.begin('signin')
        board.above('External attestation service')
        text = out.getvalue()
        self.assertIn('External attestation service', plain(text))
        self.assertLess(text.index('External attestation service'), text.rindex('Overall'))

    def test_plain_mode_is_unchanged_for_pipes(self):
        self.assertIsNone(ui.color_mode(io.StringIO()))
        out = io.StringIO()
        ui.progress('Checking registered device.', file=out)
        self.assertEqual(out.getvalue(), 'Checking registered device.\n')

    def test_colour_mode_selection(self):
        class TTY(io.StringIO):
            encoding = 'utf-8'
            def isatty(self):
                return True
        self.assertEqual(ui.color_mode(TTY(), {'TERM': 'xterm-256color'}), '256')
        self.assertEqual(ui.color_mode(TTY(), {'TERM': 'xterm', 'COLORTERM': 'truecolor'}), 'true')
        self.assertEqual(ui.color_mode(TTY(), {'TERM': 'xterm'}), '16')
        self.assertEqual(ui.color_mode(TTY(), {'TERM': 'xterm-256color', 'NO_COLOR': '1'}), 'mono')
        self.assertIsNone(ui.color_mode(TTY(), {'TERM': 'dumb'}))
        self.assertFalse(ui.unicode_ok(TTY(), {'MIRSA_ASCII': '1'}))
        self.assertTrue(ui.unicode_ok(TTY(), {}))


class FullUpdateSuccess(unittest.TestCase):
    """run.main(): sign, install confirmed, cleanup warning -> success (exit path, no report)."""
    def test_cleanup_warning_is_success_with_preserved_keychain_and_kept_session(self):
        try:
            from vendor.tests.test_sign import _make_key_cert, _make_profile, UDID
            from test_install_integrity import metadata, TEST_TEAM
        except ImportError:
            self.skipTest('payload-only signing fixtures')
        from cryptography.hazmat.primitives import hashes, serialization
        from cryptography.hazmat.primitives.serialization import pkcs7
        from mirsa_ashell import sign
        import verify_update_artifact
        key, cert = _make_key_cert()
        cert_der = cert.public_bytes(serialization.Encoding.DER)
        snapshot = metadata()
        main_meta = snapshot['apps'][update.SOURCE]
        main_meta['Entitlements'][update.KEYCHAIN] = [TEST_TEAM + '.*']
        for plug in main_meta['PlugIns'].values():
            plug['Entitlements'][update.KEYCHAIN] = [TEST_TEAM + '.*']
        plan = update.plan(copy.deepcopy(snapshot))
        update.selected_team(plan, TEST_TEAM)
        profiles = {}
        for ident, c in plan['components'].items():
            if c.get('profile_bundle', ident) != ident:
                continue
            raw = sign.parse_mobileprovision(_make_profile(key, cert, ident, team=TEST_TEAM)).plist
            raw['Entitlements'] = dict(c['entitlements'], **{update.KEYCHAIN: [TEST_TEAM + '.*']})
            profiles[ident] = pkcs7.PKCS7SignatureBuilder().set_data(plistlib.dumps(raw)).add_signer(cert, key, hashes.SHA256()).sign(serialization.Encoding.DER, [pkcs7.PKCS7Options.Binary])
        for ident, c in plan['components'].items():
            profiles[ident] = profiles[c.get('profile_bundle', ident)]
        calls, reports = [], []
        class Provider:
            state = SimpleNamespace(is_provisioned=lambda: True)
            def __init__(self, *a): pass
            def get_client_info(self): return {'client_info': 'fixture', 'user_agent': 'fixture'}
            def get_anisette_data(self): return {}
        class Account:
            spd = {'adsid': 'synthetic'}
            def __init__(self, *a): pass
            def get_app_token(self): return SimpleNamespace(token='synthetic')
            def drop(self): self.spd = None
        signed_entitlements = {}
        def device(args):
            calls.append(args[1:2] + [a for a in args if a == '--handoff'])
            if args[1] == '--mirsa-update-info':
                Path(args[2]).write_bytes(plistlib.dumps(snapshot))
                return None
            self.assertTrue(verify_update_artifact.verify(Path(args[2]), Path(args[3]))['verified'])
            import zipfile
            from mirsa_ashell import codesign
            with zipfile.ZipFile(args[2]) as z:
                exe = z.read('Payload/Mirsa.app/Mirsa')
            signed_entitlements.update(codesign.read_entitlements(exe))
            return run.NativeResult('after-confirm', None, ())
        out = io.StringIO()
        with tempfile.TemporaryDirectory() as t:
            home = Path(t)
            patches = [patch.object(run, 'UPDATE_MODE', True), patch.object(run.Path, 'home', lambda: home),
                       patch.object(run.sys.stdin, 'isatty', lambda: True),
                       patch.object(run, 'servers', lambda: [{'kind': 2, 'url': 'https://synthetic.invalid'}]),
                       patch.object(run, 'NoResyncProvider', Provider), patch.object(run, 'NoRetryGrandSlam', lambda **kw: object()),
                       patch.object(run, 'credential_form', lambda: ('synthetic@example.invalid', 'synthetic-password')),
                       patch.object(run, 'AppleAccount', Account), patch.object(run, 'login_once', lambda *a: None),
                       patch.object(run, 'DeveloperSession', lambda *a: SimpleNamespace()), patch.object(run, 'device_command', device),
                       patch.object(run.p, 'list_teams', lambda *a: [SimpleNamespace(team_id=TEST_TEAM)]),
                       patch.object(run.p, 'generate_private_key', lambda: key),
                       patch('mirsa_ashell.certificate_choice.retrieve', lambda session, team, k, *a: (SimpleNamespace(cert_der=cert_der), k)),
                       patch.object(run.p, 'ensure_device_registered', lambda *a: None),
                       patch.object(run.p, 'register_app_ids', lambda session, team, ids: {i: run.p.AppId(i, i, 'Fixture') for i in ids}),
                       patch.object(run.p, 'ensure_app_group', lambda session, team, name, group: {'identifier': group, 'applicationGroup': 'SyntheticGroup001'}),
                       patch.object(run.p, 'enable_app_group_feature', lambda *a: None), patch.object(run.p, 'assign_app_group', lambda *a: None),
                       patch.object(run.p, 'download_team_provisioning_profile', lambda session, team, ident: SimpleNamespace(encoded_profile=profiles[ident.identifier])),
                       patch('mirsa_ashell.mobileprovision._chain_builds_to_pinned', return_value=True),
                       patch('mirsa_ashell.installer_report.report_once', lambda *a, **k: reports.append(a)),
                       patch('sys.stdout', out)]
            with contextlib.ExitStack() as stack:
                for item in patches:
                    stack.enter_context(item)
                run.main()  # no exception: the update is installed
            session = home / '.mirsa/signcheck/session-for-mirsa.plist'
            self.assertTrue(session.exists())
            self.assertEqual(session.stat().st_mode & 0o777, 0o600)
            data = plistlib.loads(session.read_bytes())
            self.assertNotIn('synthetic-password', session.read_bytes().decode('latin-1'))
            self.assertEqual((data['team'], data['bundle'], data['schema']), (TEST_TEAM, update.SOURCE, 1))
        self.assertEqual(calls, [['--mirsa-update-info'], ['--install-mirsa-update']])  # no --handoff with shipped helper
        self.assertEqual(reports, [])
        self.assertEqual(signed_entitlements[update.KEYCHAIN], [TEST_TEAM + '.*'])
        text = ' '.join(out.getvalue().split())
        self.assertIn('Same as the installed Mirsa: application identifier, team identifier, keychain groups, app groups.', text)
        self.assertNotIn('sign in once', text.lower())  # keychain identity kept
        self.assertIn('Warning only: staging cleanup.', text)
        self.assertIn(' '.join(run.HANDOFF_SKIPPED.split()), text)
        self.assertIn('Mirsa installation completed. Launch has not been tested.', text)


if __name__ == '__main__':
    unittest.main()
