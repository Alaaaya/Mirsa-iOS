#!/usr/bin/env python3
"""Source contracts for the signed-folder presenter (not a device/UI test)."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]

class SignedContainerRoute55Tests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = (ROOT / 'ios-app/Apps/SignedAppsFolder.swift').read_text()
        cls.begin = cls.source.split('@MainActor private func beginContainerImport', 1)[1].split('/// Install this already-signed', 1)[0]
        cls.presenter = cls.source.split('.sheet(item: $containerImport', 1)[1].split('.task { await reload() }', 1)[0]

    def test_local_presenter_not_hidden_global_import(self):
        self.assertIn('beginContainerImport(item)', self.source)
        self.assertIn('InstallChoiceSheet(pending: pending, store: store)', self.presenter)
        self.assertNotIn('Task { await AppsStore.shared.importIPA(from: item.url) }', self.source)

    def test_missing_source_checked_before_reserving_or_importing(self):
        self.assertLess(self.begin.index('SignedAppsCatalog.available(item.url)'), self.begin.index('containerPreparing = true'))
        self.assertLess(self.begin.index('SignedAppsCatalog.available(item.url)'), self.begin.index('store.error = nil'))
        self.assertLess(self.begin.index('store.explicitIncomingInstall = true'), self.begin.index('await store.importIPA'))

    def test_double_tap_latches_before_scheduling(self):
        self.assertIn('!containerPreparing, !containerCommitting, containerImport == nil', self.begin)
        self.assertLess(self.begin.index('containerPreparing = true'), self.begin.index('Task {'))
        self.assertLess(self.presenter.index('containerCommitting = true'), self.presenter.index('containerImport = nil'))
        self.assertLess(self.presenter.index('containerCommitting = true'), self.presenter.index('Task {'))

    def test_cancel_and_commit_ownership_are_disjoint(self):
        self.assertIn('if !containerCommitting { store.cancelPending() }', self.presenter)
        self.assertIn('if id == nil, containerImport != nil, !containerCommitting', self.presenter)
        self.assertEqual(self.presenter.count('await store.commitPending('), 1)

    def test_errors_and_result_stay_on_folder(self):
        self.assertIn('containerStatus = store.error ??', self.begin)
        self.assertIn(': store.pendingInstallMessage ?? store.error ??', self.presenter)
        self.assertIn('signed-container-result', self.source)
        self.assertIn('signed-container-progress', self.source)
        self.assertIn('.interactiveDismissDisabled(containerPreparing || containerCommitting || store.pendingInstallInProgress)', self.source)

    def test_conflict_requires_explicit_choice_and_preserves_presenter(self):
        chooser = (ROOT / 'ios-app/Apps/AppsView.swift').read_text().split('struct InstallChoiceSheet:', 1)[1]
        for choice in ('replaceKeepingData', 'newIsolated', 'cancel'):
            self.assertIn('resolveContainerConflict(.' + choice + ')', chooser)
        self.assertIn('if conflict.canReplaceKeepingData', chooser)
        self.assertIn('conflict.existingID', chooser)
        self.assertIn('store.resolveContainerInstallConflict(choice, vm: vm)', chooser)
        self.assertIn('if store.pending == nil { containerImport = nil }', self.presenter)
        self.assertIn('store.pendingInstallMessage ?? containerStatus', self.source)

if __name__ == '__main__':
    unittest.main()
