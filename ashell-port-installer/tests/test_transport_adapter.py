"""Offline mocks only. No auth, pairing, socket, device or install subprocess."""
import copy
import hashlib
import os
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / 'app/vendor'), str(ROOT.parent / 'ish-installer/signcheck/live/vendor')]
from device_transport import adapter as a
from device_transport import snapshot as s

TEAM = 'A123456789'
UDID = '00000000-1234567890ABCDEF'
MAIN = s.BASE + '.' + TEAM
EXT = 'org.actual.unusual.extension'

def app():
    ent = {s.TEAM_KEY: TEAM, 'application-identifier': TEAM + '.' + MAIN,
           'keychain-access-groups': [TEAM + '.*', TEAM + '.saved'],
           'com.apple.security.application-groups': ['group.custom', 'group.second']}
    return {MAIN: {'CFBundleIdentifier': MAIN, 'Entitlements': ent,
        'PlugIns': {'MirsaLiveActivity.appex': {'CFBundleIdentifier': EXT, 'Entitlements': copy.deepcopy(ent)}}}}

def reply(apps=None):
    return {'Status': 'Complete', 'LookupResult': copy.deepcopy(app() if apps is None else apps)}

class Service:
    def __init__(self, replies):
        self.replies, self.sent, self.limits, self.closed = list(replies), [], [], False
        self.send_error = None
    def send(self, value, **kwargs):
        self.sent.append(value)
        if self.send_error: raise self.send_error
    def recv(self, timeout=60, max_size=65536):
        self.limits.append((timeout, max_size))
        value = self.replies.pop(0)
        if isinstance(value, BaseException): raise value
        return value
    def close(self): self.closed = True

class Afc:
    def __init__(self):
        self.uploads, self.removes, self.closed = [], [], False
        self.mkdir_error = self.cleanup_error = self.upload_error = self.mutate = None
        self.bad_progress = False
    def mkdir(self, path, **kwargs):
        if self.mkdir_error: raise self.mkdir_error
    def write_file(self, path, file, total, progress):
        self.uploads.append(path)
        if self.mutate: self.mutate()
        data = bytearray()
        while True:
            chunk = file.read(1 << 20)
            if not chunk: break
            data.extend(chunk)
            progress(total + 1 if self.bad_progress else len(data), total)
            if self.upload_error: raise self.upload_error
        self.data = bytes(data)
    def remove(self, path, **kwargs):
        self.removes.append(path)
        if self.cleanup_error: raise self.cleanup_error
    def close(self): self.closed = True

class SnapshotTests(unittest.TestCase):
    def test_exact_shape_order_actual_ext_shared_hint(self):
        raw = app()
        raw[MAIN]['IconData'] = b'x' * 100000
        main = s.compact_snapshot(raw, UDID)
        self.assertEqual(set(main), {'udid', 'apps', 'catalog_complete'})
        meta = main['apps'][MAIN]
        self.assertNotIn('IconData', meta)
        self.assertEqual(meta['Entitlements']['keychain-access-groups'], [TEAM + '.*', TEAM + '.saved'])
        ext = meta['PlugIns']['MirsaLiveActivity.appex']
        self.assertEqual(ext['CFBundleIdentifier'], EXT)
        self.assertTrue(ext['_mirsa_entitlements_equal_main'])
    def test_optional_hints_not_identity_gates(self):
        for value in (None, False, {}, {'bad': False}, {'bad': {'Entitlements': 'wrong'}}):
            raw = app(); raw[MAIN]['PlugIns'] = value
            raw[MAIN]['Entitlements'] = 'bad'; raw[MAIN]['CFBundleIdentifier'] = 'org.other.app'
            self.assertEqual(s.validate(raw), MAIN)
            self.assertIn(MAIN, s.compact_snapshot(raw, UDID)['apps'])
    def test_group_lists_all_or_nothing(self):
        for bad in ([], ['ok', 3], [''], ['x' * 256], ['x'] * 33):
            self.assertNotIn('keychain-access-groups', s.compact_component({'Entitlements': {'keychain-access-groups': bad}})['Entitlements'])
    def test_shared_hint_absent_empty_equal_distinct(self):
        for ent, shared in ((None, True), ({}, True), ({'extra': 'x'}, False)):
            raw = app(); raw[MAIN]['PlugIns']['MirsaLiveActivity.appex']['Entitlements'] = ent
            self.assertEqual(s.compact_snapshot(raw, UDID)['apps'][MAIN]['PlugIns']['MirsaLiveActivity.appex']['_mirsa_entitlements_equal_main'], shared)
    def test_full_dictionary_comparison_before_hint_compaction(self):
        raw = app(); raw[MAIN]['Entitlements']['unretained'] = 'different'
        self.assertFalse(s.compact_snapshot(raw, UDID)['apps'][MAIN]['PlugIns']['MirsaLiveActivity.appex']['_mirsa_entitlements_equal_main'])
    def test_fresh_only_after_complete_success(self):
        empty = s.compact_snapshot(s.catalog_response(reply({})), UDID); empty['selected_team'] = TEAM
        self.assertEqual(s.select_target(empty, {}), MAIN)
        for state in ({}, {'catalog_complete': False, 'selected_team': TEAM}, {'catalog_complete': True, 'selected_team': 'bad'}):
            with self.assertRaises(s.SnapshotError): s.select_target(state, {})
    def test_unknown_namespace_is_not_absence(self):
        for bundle in (s.BASE + '.BAD', s.BASE + '.setup.evil', s.BASE + '.liveactivity', s.BASE + '.signcheck.BAD'):
            with self.assertRaises(s.SnapshotError): s.catalog_response(reply({bundle: {'CFBundleIdentifier': bundle}}))
    def test_known_exclusions_and_unique_main_with_unknown(self):
        for bundle in (s.BASE + '.setup', s.BASE + '.setup.' + TEAM, s.BASE + '.signcheck.' + TEAM):
            self.assertEqual(s.catalog_response(reply({bundle: {'CFBundleIdentifier': bundle}})), {})
        raw = app(); raw[s.BASE + '.other'] = {'CFBundleIdentifier': s.BASE + '.other'}
        self.assertEqual(set(s.catalog_response(reply(raw))), {MAIN})
    def test_validate_unrelated_entries_before_discard(self):
        for bad in ({'a.b': False}, {'a.b': {}}, {'bad/id': {'CFBundleIdentifier': 'bad/id'}}):
            raw = app(); raw.update(bad)
            with self.assertRaises(s.SnapshotError): s.catalog_response(reply(raw))
    def test_partial_error_malformed_never_fresh(self):
        for bad in ({}, [], {'LookupResult': []}, {'LookupResult': {}, 'Status': 'Listing'},
                    {'LookupResult': {}, 'CurrentList': []}, {'LookupResult': {}, 'Error': ''}, {'LookupResult': {}, 'ErrorDescription': 'private'}):
            with self.assertRaises(s.SnapshotError): s.catalog_response(bad)
    def test_catalog_count_ambiguity_snapshot_size(self):
        many = {'org.app.' + str(i): {'CFBundleIdentifier': 'org.app.' + str(i)} for i in range(8193)}
        with self.assertRaises(s.SnapshotError): s.catalog_response(reply(many))
        raw = app(); raw[s.BASE] = {}
        with self.assertRaises(s.SnapshotError): s.catalog_response(reply(raw))
        raw = app(); raw[MAIN]['PlugIns'] = {str(i): {'CFBundleIdentifier': 'org.ext.' + str(i)} for i in range(1000)}
        with self.assertRaises(s.SnapshotError): s.compact_snapshot(raw, UDID)
    def test_team_priority_safe_identity_utf8_limits(self):
        raw = app(); raw[MAIN]['Entitlements'][s.TEAM_KEY] = 'Z987654321'
        self.assertEqual(s.installed_team(raw), 'Z987654321')
        del raw[MAIN]['Entitlements']; self.assertEqual(s.installed_team(raw), TEAM)
        self.assertEqual(s.installed_team({s.BASE: {}}), '')
        self.assertTrue(s.candidate(s.BASE + '.ab12345678'))
        for bad in ('../bad', 'a', 'a..b', 'a.b\n', 'a/b.c'): self.assertFalse(s.safe_bundle(bad))
        self.assertNotIn('Path', s.compact_component({'Path': 'é' * 2049}))

class AdapterTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.ipa = Path(self.temp.name) / 'Mirsa.ipa'; self.data = bytes(range(256)) * 4097; self.ipa.write_bytes(self.data)
        self.session = NS(udid=UDID, properties={'UniqueDeviceID': UDID})
        self.record = NS(peer=NS(udid=UDID, identifier='test-peer', public_key=b'p' * 32))
        self.services, self.afc, self.events = [], Afc(), []
        for p in (patch.object(a.ServiceConn, 'open', side_effect=lambda *args, **kwargs: self.services.pop(0)),
                  patch.object(a.Afc, 'open', return_value=self.afc)):
            p.start(); self.addCleanup(p.stop)
        self.verifier = patch.object(a, '_verify_artifact', return_value=None)
        self.verify = self.verifier.start(); self.addCleanup(self.verifier.stop)
        self.transport = a.DeviceTransport(self.session, self.record, self.events.append)
    def take(self, apps=None):
        service = Service([reply(apps)]); self.services.append(service)
        value = self.transport.snapshot()
        self.assertTrue(service.closed)
        self.assertEqual(service.sent, [{'Command': 'Lookup', 'ClientOptions': {'ApplicationType': 'User'}}])
        self.assertEqual(service.limits[0][1], 16 << 20)
        return value
    def state(self, apps=None):
        state = self.take(apps); state.update(selected_team=TEAM, target_bundle=MAIN,
            artifact_sha256=hashlib.sha256(self.data).hexdigest(), certificate_der=b'c' * 128)
        return state
    def bound(self, apps=None):
        state = self.state(apps); self.transport.bind_artifact(self.ipa, state); return state
    def prepare(self, statuses=None, apps=None, confirm=None):
        self.services.extend([Service([reply(apps)]), Service([reply(apps)])])
        proxy = Service(statuses if statuses is not None else [{'Status': 'CreatingPlaceholder'}, {'Status': 'Complete'}])
        confirm_service = Service([reply(app() if confirm is None else confirm)])
        self.services.extend([proxy, confirm_service]); self.confirm_service = confirm_service
        return proxy
    def test_single_upload_install_complete_and_readonly_confirmation(self):
        state = self.bound(); proxy = self.prepare(); result = self.transport.install(self.ipa, state)
        self.assertTrue(result.confirmed); self.assertEqual(result.handoff, 'skipped')
        self.assertEqual(len(self.afc.uploads), 1); self.assertEqual(self.afc.data, self.data)
        self.assertEqual(len(proxy.sent), 1); self.assertEqual(proxy.sent[0]['Command'], 'Install')
        self.assertEqual(self.afc.removes, self.afc.uploads); self.assertTrue(proxy.closed and self.afc.closed)
        self.assertFalse(self.services); self.assertEqual(self.verify.call_count, 2)
        self.assertEqual(self.confirm_service.sent, [{'Command': 'Lookup', 'ClientOptions': {'ApplicationType': 'Any', 'BundleIDs': [MAIN]}}])
        self.assertEqual(self.confirm_service.limits[0][1], 65536)
        self.assertEqual([x.percent for x in self.events if x.phase == 'upload'][-1], 100)
        self.assertRegex(self.afc.uploads[0], r'^PublicStaging/MirsaSigncheck-[0-9a-f]{16}\.ipa$')
    def test_one_shot_after_confirmed(self):
        state = self.bound(); self.prepare(); self.transport.install(self.ipa, state)
        with self.assertRaises(a.TransportError): self.transport.install(self.ipa, state)
    def test_unissued_or_missing_artifact_binding(self):
        state = {'udid': UDID, 'apps': {}, 'catalog_complete': True}
        with self.assertRaises(s.SnapshotError): self.transport.bind_artifact(self.ipa, state)
        with self.assertRaises(s.SnapshotError): self.transport.install(self.ipa, state)
    def test_wrong_digest_target_or_mutated_state(self):
        state = self.state(); state['artifact_sha256'] = '0' * 64
        with self.assertRaises(a.TransportError): self.transport.bind_artifact(self.ipa, state)
        state['artifact_sha256'] = hashlib.sha256(self.data).hexdigest(); state['target_bundle'] = s.BASE
        with self.assertRaises(a.TransportError): self.transport.bind_artifact(self.ipa, state)
        state['target_bundle'] = MAIN; self.transport.bind_artifact(self.ipa, state); state['selected_team'] = 'Z987654321'
        with self.assertRaises(s.SnapshotError): self.transport.install(self.ipa, state)
        self.assertFalse(self.afc.uploads)
    def test_signature_failure_sanitized(self):
        state = self.state(); self.verify.side_effect = ValueError('private credentials')
        with self.assertRaises(a.TransportError) as ctx: self.transport.bind_artifact(self.ipa, state)
        self.assertNotIn('private', str(ctx.exception)); self.assertIsNone(ctx.exception.__cause__)
    def test_current_device_and_record_binding(self):
        for which in ('device', 'peer'):
            session, record = copy.deepcopy(self.session), copy.deepcopy(self.record)
            transport = a.DeviceTransport(session, record)
            if which == 'device': session.properties['UniqueDeviceID'] = '1' * 24
            else: record.peer.public_key = b'x' * 32
            with self.assertRaises(s.SnapshotError): transport.snapshot()
        self.record.peer.udid = ''
        with self.assertRaises(s.SnapshotError): a.DeviceTransport(self.session, self.record)
    def test_optional_hint_change_warns_not_blocks(self):
        state = self.bound(); changed = app(); changed[MAIN]['Entitlements'] = {'different': 'hint'}
        self.prepare(apps=changed); result = self.transport.install(self.ipa, state)
        self.assertIn('installed-hints-changed', result.warnings)
    def test_target_change_before_upload_blocks(self):
        state = self.bound(); self.services.append(Service([reply({s.BASE: {}})]))
        with self.assertRaises(s.SnapshotError): self.transport.install(self.ipa, state)
        self.assertFalse(self.afc.uploads)
    def test_target_change_after_upload_blocks_and_cleans(self):
        state = self.bound(); self.services.extend([Service([reply()]), Service([reply({})])])
        with self.assertRaises(s.SnapshotError): self.transport.install(self.ipa, state)
        self.assertEqual(self.afc.removes, self.afc.uploads)
    def test_fresh_verified_absent_installs(self):
        state = self.bound({}); proxy = self.prepare(apps={})
        self.assertTrue(self.transport.install(self.ipa, state).confirmed); self.assertEqual(len(proxy.sent), 1)
    def test_fresh_cannot_become_update(self):
        state = self.bound({}); self.services.append(Service([reply()]))
        with self.assertRaises(s.SnapshotError): self.transport.install(self.ipa, state)
        self.assertFalse(self.afc.uploads)
    def test_lookup_timeout_or_error_never_fresh(self):
        for error in (TimeoutError('private'), ConnectionError('private')):
            service = Service([error]); self.services.append(service)
            with self.assertRaises(s.SnapshotError) as ctx: self.transport.snapshot()
            self.assertNotIn('private', str(ctx.exception)); self.assertTrue(service.closed)
    def test_cleanup_failure_is_success_warning(self):
        state = self.bound(); self.prepare(); self.afc.cleanup_error = RuntimeError('private path')
        result = self.transport.install(self.ipa, state)
        self.assertTrue(result.confirmed and result.cleanup_warning); self.assertIn('cleanup-failed', result.warnings)
    def test_existing_staging_directory_tolerated_only_code16(self):
        state = self.bound(); self.prepare(); error = RuntimeError(); error.code = 16; self.afc.mkdir_error = error
        self.assertTrue(self.transport.install(self.ipa, state).confirmed)
    def test_other_mkdir_failure_blocks(self):
        state = self.bound(); self.services.append(Service([reply()])); error = RuntimeError(); error.code = 9; self.afc.mkdir_error = error
        with self.assertRaises(a.TransportError): self.transport.install(self.ipa, state)
        self.assertFalse(self.afc.uploads)
    def test_upload_error_cleans_without_install(self):
        state = self.bound(); self.services.append(Service([reply()])); self.afc.upload_error = ConnectionError('private')
        with self.assertRaises(a.TransportError): self.transport.install(self.ipa, state)
        self.assertEqual(self.afc.removes, self.afc.uploads)
    def test_modified_source_before_install_not_uploaded(self):
        state = self.bound(); self.services.append(Service([reply()])); self.ipa.write_bytes(b'x' * len(self.data))
        with self.assertRaises(a.TransportError): self.transport.install(self.ipa, state)
        self.assertFalse(self.afc.uploads)
    def test_symlink_rejected(self):
        state = self.bound(); link = self.ipa.with_suffix('.link'); link.symlink_to(self.ipa); self.services.append(Service([reply()]))
        with self.assertRaises(a.TransportError): self.transport.install(link, state)
        self.assertFalse(self.afc.uploads)
    def test_bad_progress_blocks_install(self):
        state = self.bound(); self.services.append(Service([reply()])); self.afc.bad_progress = True
        with self.assertRaises(a.TransportError): self.transport.install(self.ipa, state)
    def test_interrupt_after_install_send_is_unknown_and_never_retries(self):
        state = self.bound(); proxy = self.prepare([{'Status': 'CreatingPlaceholder'}, ConnectionError('private')])
        with self.assertRaises(a.UnknownOutcome): self.transport.install(self.ipa, state)
        with self.assertRaises(a.TransportError): self.transport.install(self.ipa, state)
        self.assertEqual(len(proxy.sent), 1)
    def test_partial_request_write_is_unknown(self):
        state = self.bound(); proxy = self.prepare(); proxy.send_error = BrokenPipeError('private')
        with self.assertRaises(a.UnknownOutcome): self.transport.install(self.ipa, state)
        self.assertEqual(len(proxy.sent), 1)
    def test_device_error_symbol_only(self):
        state = self.bound(); self.prepare([{'Error': 'ApplicationVerificationFailed', 'ErrorDescription': 'private cert'}])
        with self.assertRaises(a.TransportError) as ctx: self.transport.install(self.ipa, state)
        self.assertNotIsInstance(ctx.exception, a.UnknownOutcome); self.assertEqual(ctx.exception.protocol_error, 'ApplicationVerificationFailed')
        self.assertNotIn('private', str(ctx.exception))
    def test_malformed_status_unknown(self):
        state = self.bound(); self.prepare([{'Status': 'Complete', 'PercentComplete': True}])
        with self.assertRaises(a.UnknownOutcome): self.transport.install(self.ipa, state)
    def test_unknown_status_redacted(self):
        state = self.bound(); self.prepare([{'Status': 'private/token', 'PercentComplete': 5}, {'Status': 'Complete'}])
        self.transport.install(self.ipa, state)
        self.assertIn('Other', [x.status for x in self.events]); self.assertNotIn('private', repr(self.events))
    def test_complete_without_readonly_target_is_unknown(self):
        state = self.bound(); proxy = self.prepare(confirm={})
        with self.assertRaises(a.UnknownOutcome) as ctx: self.transport.install(self.ipa, state)
        self.assertEqual(ctx.exception.substage, 'install-confirm'); self.assertEqual(len(proxy.sent), 1)
    def test_status_frame_count_limit(self):
        state = self.bound(); self.prepare([{'Status': 'InstallingApplication'}] * 1024)
        with self.assertRaises(a.UnknownOutcome): self.transport.install(self.ipa, state)
    def test_terminal_failure_not_install_failure(self):
        state = self.bound(); self.prepare()
        def bad_ui(event): raise RuntimeError('terminal')
        self.assertTrue(self.transport.install(self.ipa, state, bad_ui).confirmed)
    def test_close_forgets_authority_not_caller_session(self):
        self.transport.close()
        with self.assertRaises(a.TransportError): self.transport.snapshot()
        self.assertFalse(hasattr(self.session, 'closed'))
    def test_private_copy_path_swap_cannot_mix_signed_bytes(self):
        state = self.state(); verified = []
        def verify(private, state):
            private = Path(private); verified.append(private)
            self.assertNotEqual(private, self.ipa)
            self.assertEqual(private.read_bytes(), self.data)
            self.assertEqual(private.stat().st_mode & 0o777, 0o600)
            self.assertEqual(private.parent.stat().st_mode & 0o777, 0o700)
            replacement = self.ipa.with_suffix('.replacement'); replacement.write_bytes(b'z' * len(self.data)); os.replace(replacement, self.ipa)
        self.verify.side_effect = verify; self.transport.bind_artifact(self.ipa, state)
        self.assertFalse(verified[-1].exists())
        self.ipa.write_bytes(self.data); self.prepare(); self.transport.install(self.ipa, state)
        self.assertEqual(self.afc.data, self.data); self.assertTrue(all(not p.exists() for p in verified))
    def test_private_copy_deleted_on_verifier_failure(self):
        state = self.state(); paths = []
        def broken(private, state): paths.append(Path(private)); raise ValueError('private')
        self.verify.side_effect = broken
        with self.assertRaises(a.TransportError): self.transport.bind_artifact(self.ipa, state)
        self.assertTrue(paths); self.assertFalse(paths[0].parent.exists())
    def test_overall_status_timeout_is_unknown(self):
        state = self.bound(); proxy = self.prepare()
        with patch.object(a.time, 'monotonic', side_effect=[0, 301]):
            with self.assertRaises(a.UnknownOutcome): self.transport.install(self.ipa, state)
        self.assertFalse(proxy.limits)
    def test_remaining_status_deadline_bounds_recv(self):
        state = self.bound(); proxy = self.prepare([{'Status': 'Complete'}])
        with patch.object(a.time, 'monotonic', side_effect=[0, 290]):
            self.transport.install(self.ipa, state)
        self.assertEqual(proxy.limits, [(10, 65536)])
    def test_progress_malformed_statuses_are_unknown(self):
        for value in ({}, {'Status': ''}, {'Status': 'x' * 129}, {'Status': 'Complete', 'PercentComplete': 101}, []):
            self.transport = a.DeviceTransport(self.session, self.record); self.services.clear()
            state = self.bound(); self.prepare([value])
            with self.subTest(value=value), self.assertRaises(a.UnknownOutcome):
                self.transport.install(self.ipa, state)
    def test_description_only_error_redacted(self):
        state = self.bound(); self.prepare([{'Status': 'Complete', 'ErrorDescription': 'private'}])
        with self.assertRaises(a.TransportError) as ctx: self.transport.install(self.ipa, state)
        self.assertEqual(ctx.exception.protocol_error, 'redacted')
    def test_extra_confirmation_target_is_unknown(self):
        state = self.bound(); self.prepare(confirm={MAIN: {}, s.BASE: {}})
        with self.assertRaises(a.UnknownOutcome): self.transport.install(self.ipa, state)
    def test_confirmation_error_is_unknown(self):
        state = self.bound(); self.prepare(); self.confirm_service.replies = [ConnectionError('private')]
        with self.assertRaises(a.UnknownOutcome): self.transport.install(self.ipa, state)
    def test_private_copy_deleted_after_install_failure(self):
        paths = []
        self.verify.side_effect = lambda private, state: paths.append(Path(private))
        state = self.bound(); self.prepare([ConnectionError('private')])
        with self.assertRaises(a.UnknownOutcome): self.transport.install(self.ipa, state)
        self.assertEqual(len(paths), 2); self.assertTrue(all(not x.parent.exists() for x in paths))
    def test_real_baseline_verifier_rejects_unsigned_archive(self):
        state = self.state(); self.verifier.stop()
        with self.assertRaises(a.TransportError): self.transport.bind_artifact(self.ipa, state)
        self.assertFalse(self.afc.uploads)

if __name__ == '__main__': unittest.main()
