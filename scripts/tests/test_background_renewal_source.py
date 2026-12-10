"""Source contracts only, not an iOS compile, device receipt, or locked run."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]

def read(path):
    return (ROOT / path).read_text()

def section(source, first, last):
    return source.split(first, 1)[1].split(last, 1)[0]

class BackgroundRenewalSourceTests(unittest.TestCase):
    def setUp(self):
        self.store = read('ios-app/Apps/AppsStore.swift')
        self.native = read('rust-core/src/sideload.rs')
        self.bridge = read('ios-app/Apps/SideloadService.swift')
        self.coordinator = read('ios-app/Apps/MirsaNativeRefresh.swift')

    def test_self_renewal_hold_and_no_legacy_bypass(self):
        self.assertIn('static let isReady = false', self.coordinator)
        self.assertIn('includeLegacySelf: Bool = false', self.store)
        self.assertIn('if includeLegacySelf, MirsaNativeRefresh.isReady, !Task.isCancelled', self.store)
        self.assertLess(self.coordinator.index('guard Self.isReady else'), self.coordinator.index('MirsaSelfRenewReceipt.recordPending'))

    def test_only_existing_all_intent_becomes_background(self):
        intents = read('ios-app/Apps/AppsIntents.swift')
        part = section(intents, 'struct RefreshAllAppsIntent:', 'struct OpenAppInMirsaIntent:')
        self.assertIn('openAppWhenRun = false', part)
        self.assertIn('supportedModes: IntentModes { .background }', part)
        self.assertIn('backgroundOnly: true', part)
        self.assertNotIn('requestAuthorization', part)
        self.assertNotIn('AutoUpdateRunner', part)

    def test_scheduler_uses_truthful_existing_coordinator_and_once_completion(self):
        part = section(self.store, 'nonisolated static func registerBackgroundTask()', '\n    func scheduleBackgroundRefresh')
        self.assertIn('MirsaRenewalCoordinator.run(', part)
        self.assertIn('backgroundOnly: true', part)
        self.assertIn('work.cancel(); completion.finish(false)', part)
        self.assertIn('completion.finish(result.succeeded && !Task.isCancelled)', part)
        self.assertNotIn('n >= 0', part)
        self.assertIn('let current = task; task = nil', self.store)
        self.assertIn('BGAppRefreshTaskRequest(identifier:', self.store)

    def test_background_does_not_enter_uncancellable_container_signing(self):
        self.assertIn('renewContainers: !backgroundOnly && containerPolicy == .changedCertificateOnly', self.coordinator)
        part = section(self.coordinator, 'if backgroundOnly {', '} else {\n        switch containerPolicy')
        self.assertNotIn('await store.resign(', part)
        self.assertIn('containersOK = false', part)

    def test_native_policy_covers_cached_callbacks_before_any_ui_dispatch(self):
        part = section(self.native, 'async fn ask(', '\nfn max_certs_box')
        self.assertLess(part.index('renewal_operation::deny_prompt()'), part.index('spawn_blocking'))
        self.assertIn('max_certs_box(s.prompt, s.prompt_ctx)', self.native)
        self.assertIn('max_certs_box(prompt, ctx)', self.native)

    def test_login_persists_foreground_capable_callback_with_scoped_policy(self):
        part = section(self.bridge, 'static func login(email:', 'private static func pairingPath()')
        self.assertNotIn('denyPrompt', part)
        self.assertIn('guard al_sl_renewal_is_noninteractive() == 0', part)
        self.assertIn('anisette, prompt, nil, &out, &err)', part)
        self.assertIn('al_sl_login(email, password, anisette, prompt, nil, &out, &err)', part)

    def test_native_session_publish_rechecks_cancellation_under_lock(self):
        part = section(self.native, 'async fn login(', '\nasync fn identity(')
        lock = part.index('let mut slot = session_lock().lock().await;')
        checkpoint = part.index('renewal_operation::checkpoint()?', lock)
        self.assertLess(checkpoint, part.index('*slot = Some(Session'))

    def test_native_gate_after_afc_before_both_proxy_submissions(self):
        vendor = read('rust-core/vendor/isideload/src/sideload/install.rs')
        self.assertEqual(vendor.count('before_submit()?;'), 2)
        for name, end in [('pub async fn install_app_with_gate(', '/// Installs'), ('pub async fn install_app_rsd_with_gate(', 'fn get_dir_size')]:
            part = section(vendor, name, end)
            self.assertLess(part.index('afc_upload_dir('), part.index('before_submit()?;'))
            self.assertLess(part.index('before_submit()?;'), part.index('.install_with_callback('))
        self.assertEqual(self.native.count('renewal_operation::before_submit()'), 2)

    def test_success_is_after_device_completion_not_queue(self):
        part = section(self.native, 'async fn install(', '\nasync fn uninstall(')
        self.assertLess(part.index('res.map_err('), part.index('record_confirmed(&receipt)?'))
        proxy = read('rust-core/vendor/idevice/src/services/installation_proxy.rs')
        watcher = section(proxy, 'async fn watch_completion', '#[cfg(feature = "rsd")]')
        self.assertIn('self.idevice.read_plist().await?', watcher)
        self.assertIn('operation_error(&res)', watcher)
        self.assertIn('c == "Complete"', watcher)

    def test_unknown_install_durable_receipt_and_no_fabricated_expiry(self):
        self.assertIn('else if renewal == nil { app.expires =', self.store)
        self.assertIn('record_target(&receipt)?', self.native)
        self.assertIn('record_confirmed(&receipt)?', self.native)
        control = read('rust-core/src/renewal_operation.rs')
        self.assertLess(control.index('receipt["stage"] = "submitted"'), control.index('s.submitted = true'))
        journal = read('rust-core/src/renewal_journal.rs')
        self.assertLess(journal.index('file.sync_all()?'), journal.index('fs::rename'))
        self.assertIn('File::open(parent)?.sync_all()?', journal)

    def test_singleflight_and_cancel_owned_operation(self):
        part = section(self.store, 'private func renewCurrent(', '\n    func refresh(_ app:')
        self.assertLess(part.index('if let existing = renewals[id]'), part.index('let renewal = RenewalOperation(noninteractive: backgroundOnly)'))
        self.assertIn('renewals.isEmpty && busy == nil', part)
        self.assertIn('onCancel: { renewal.cancel(); task.cancel() }', part)
        self.assertIn('generation == accountGeneration', part)
        perform = section(self.bridge, 'func perform<T>', 'static let cancelledMessage')
        self.assertIn('withTaskCancellationHandler', perform)
        self.assertIn('onCancel: { self.cancel() }', perform)

    def test_account_switch_cancels_before_generation_change(self):
        for name, end in [('func signIn(', 'func ensureSession('), ('func signOut()', '/// Team ID')]:
            part = section(self.store, name, end)
            self.assertLess(part.index('cancelRenewals()'), part.index('accountGeneration = UUID()'))
        part = section(self.store, 'func refreshAllDetailed(', '// MARK: Move / delete')
        self.assertIn('if renewed.succeeded && generation == accountGeneration', part)
        self.assertIn('if Task.isCancelled || generation != accountGeneration', part)

    def test_keychain_noninteractive_no_attribute_migration(self):
        part = section(self.bridge, 'static func read(_ key:', 'static func get(')
        self.assertIn('noninteractive || al_sl_renewal_is_noninteractive() == 1', part)
        self.assertIn('kSecUseAuthenticationUIFail', part)
        self.assertIn('al_sl_renewal_require_foreground()', self.bridge)
        self.assertIn('let control = crate::renewal_operation::checkpoint();', self.native)
        self.assertIn('Keychain.readLogin(noninteractive: renewal?.noninteractive == true)', self.store)

    def test_noninteractive_keychain_writes_keep_the_same_no_ui_query(self):
        part = section(self.bridge, 'static func write(_ key:', 'static func set(')
        self.assertLess(part.index('kSecUseAuthenticationUIFail'), part.index('security.update('))
        self.assertIn('var add = query', part)
        self.assertNotIn('SecItemDelete', part)

    def test_terminal_app_receipt_is_not_hidden_by_late_owner_cancellation(self):
        part = section(self.store, 'private func renewCurrent(', '\n    func refresh(')
        self.assertIn('return !Task.isCancelled && generation == accountGeneration ? result : .cancelled', part)
        self.assertNotIn('return succeeded && !Task.isCancelled', part)
        report = section(self.store, 'func refreshAllDetailed(', '// MARK: Move / delete')
        self.assertIn('if renewed.succeeded && generation == accountGeneration', report)
        # Overall run still reports cancellation, after preserving app-level receipts.
        self.assertIn('succeeded: false, message: lines.joined', self.coordinator)

    def test_single_intent_uses_typed_controlled_result_not_shared_error(self):
        part = section(read('ios-app/Apps/AppsIntents.swift'), 'struct RefreshAppIntent:', 'struct RefreshAllAppsIntent:')
        self.assertNotIn('ensureSession()', part)
        self.assertNotIn('store.error', part)
        self.assertIn('backgroundOnly: true', part)
        self.assertIn('result.message', part)

    def test_outer_native_worker_errors_reapply_submission_policy(self):
        for first, last in [('fn al_sl_renewal_login(', '/// Cancellation-aware session'),
                            ('fn al_sl_renewal_session(', '/// 1 when a session'),
                            ('fn al_sl_renewal_install(', '/// Explicit update/fresh boundary')]:
            part = section(self.native, first, last)
            self.assertLess(part.index('let control = op.clone();'), part.index('let res = guarded('))
            self.assertIn('write_result(control.normalize_result(res), out_json, out_error)', part)

    def test_missing_metadata_is_rejected_before_native_submission(self):
        part = section(self.native, 'async fn install(', '\nasync fn uninstall(')
        self.assertLess(part.index('bundle_id.is_empty()'), part.index('install_app_rsd_with_gate'))
        self.assertLess(part.index('expires.is_some_and'), part.index('install_app_with_gate'))

    def test_confirmed_receipt_requires_catalog_ack_before_removal(self):
        part = section(self.store, 'private func renewCurrent(', '\n    /// Re-install every real app')
        self.assertLess(part.index('try self.commitRenewal(current)'), part.index('try RenewalFiles.acknowledge'))
        self.assertIn('try handle.synchronize()', self.store)
        self.assertIn('try RenewalFiles.syncDirectory', self.store)
        self.assertIn('ProfileUUID', self.native)
        self.assertIn('profile_id == Some(uuid) && expires == receipt["expires"].as_f64()', self.native)

    def test_scoped_protection_and_access_preflight(self):
        self.assertIn('completeUntilFirstUserAuthentication', self.bridge)
        self.assertIn('if background {', self.bridge)
        self.assertIn('try RenewalFiles.prepare(source', self.store)
        self.assertIn('try RenewalFiles.prepare(pairing', self.store)
        self.assertIn('catalogLoadFailure', self.store)
        self.assertIn('try RenewalFiles.writable', self.store)
        self.assertNotIn('withIntermediateDirectories: true, attributes:', self.store)

    def test_identity_bootstrap_and_ownership_checks_never_authenticate(self):
        for first, last in [('private func restoreSavedDeveloperIdentity()', 'private func ownsAccountRequest('),
                            ('private func ownsAccountRequest(', '// Every write transfers ownership')]:
            part = section(self.store, first, last)
            self.assertIn('Keychain.readLogin(noninteractive: true)', part)
            self.assertNotIn('Keychain.readLogin()', part)

    def test_mutation_does_not_overlap_renewal_for_same_app(self):
        for name, end in [('func delete(', 'private func removeLocalApp('), ('func move(', 'func delete(')]:
            part = section(self.store, name, end)
            self.assertIn('guard renewals[app.id] == nil', part)

if __name__ == '__main__':
    unittest.main()
