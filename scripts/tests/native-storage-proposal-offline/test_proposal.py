import copy
import itertools
import json
import unittest
from proposal import *


def journal(**changes):
    obj = dict(v=1, relationship='relationship', tx='tx', prior='old', candidate='new', phase='ISSUED')
    obj.update(changes)
    return json.dumps(obj, sort_keys=True, separators=(',', ':')).encode('ascii')


class Storage(unittest.TestCase):
    def setup_flow(self):
        store, locks = MockStore(), MockLocks()
        lease = locks.acquire('mirsa', 'shared-inode', 'button')
        return store, locks, lease, MockEnrollment(store, locks, lease)

    def test_pointer_hidden_lock_indistinguishable(self):
        self.assertEqual(pointer_observation_with_hidden_lock(False),
                         pointer_observation_with_hidden_lock(True))

    def test_atomic_pointer_is_not_old_pointer_preservation(self):
        store = MockStore(); store.add_immutable('new', Item('tx', 'new-bytes'))
        self.assertEqual(store.unsafe_atomic_pointer_update('new'), 'SUCCESS_CALLBACK')
        self.assertNotEqual(store.pointer, store.prior)
        self.assertEqual(store.namespace['old'], Item('prior-tx', 'prior-bytes'))
        self.assertEqual(store.startup_selection(), 'UNSUPPORTED')

    def test_shared_namespace_prior_collision_and_empty(self):
        store = MockStore()
        self.assertEqual(store.add_immutable('old', Item('tx', 'replacement')), 'REJECT')
        empty = MockStore(prior=None, namespace={}, pointer=None)
        self.assertEqual(empty.add_immutable('old', Item('tx', 'candidate')), 'ADDED')
        self.assertIsNone(empty.prior); self.assertIsNone(empty.pointer)

    def test_add_only_collision(self):
        store = MockStore(); store.add_immutable('new', Item('tx', 'first'))
        self.assertEqual(store.add_immutable('new', Item('tx', 'other')), 'REJECT')
        self.assertEqual(store.namespace['new'].value, 'first')

    def test_success_callback_no_continuity_no_acceptance(self):
        store, locks, lease, flow = self.setup_flow()
        flow.issue('tx', 'new', 'candidate'); flow.complete_actual_write()
        self.assertEqual(flow.callback(True), 'UNCERTAIN')
        self.assertEqual(flow.promote(), 'UNSUPPORTED')
        self.assertEqual(store.pointer, 'old')

    def test_late_write_and_callback_after_denial(self):
        store, locks, lease, flow = self.setup_flow()
        flow.issue('tx', 'new', 'candidate'); flow.deny(); locks.release(lease)
        self.assertEqual(flow.complete_actual_write(), 'ADDED')
        self.assertEqual(flow.callback(True), 'IGNORED_DENIED')
        self.assertEqual(store.quarantined_labels(), frozenset({'new'}))
        self.assertEqual(store.pointer, 'old')

    def test_event_interleavings_keep_prior_and_no_activation(self):
        events = ('write', 'success', 'error', 'deny', 'lose-lock')
        for trace in itertools.product(events, repeat=4):
            store, locks, lease, flow = self.setup_flow()
            flow.issue('tx', 'new', 'candidate')
            for event in trace:
                if event == 'write': flow.complete_actual_write()
                elif event == 'success': flow.callback(True)
                elif event == 'error': flow.callback(False)
                elif event == 'deny': flow.deny()
                else: locks.release(lease)
                self.assertEqual(store.pointer, 'old', trace)
                self.assertEqual(store.namespace['old'], Item('prior-tx', 'prior-bytes'), trace)
                self.assertEqual(flow.promote(), 'UNSUPPORTED', trace)
                self.assertEqual(store.startup_selection(), 'UNSUPPORTED', trace)

    def test_lease_same_inode_serializes_cooperators_only(self):
        locks = MockLocks(); first = locks.acquire('mirsa', 'shared', 'button')
        self.assertIsNone(locks.acquire('mirsa', 'shared', 'intent'))
        locks.release(first)
        second = locks.acquire('mirsa', 'shared', 'intent')
        self.assertFalse(locks.release(first)); self.assertTrue(locks.valid(second))

    def test_other_container_or_replaced_inode_allows_second_owner(self):
        locks = MockLocks(); locks.acquire('mirsa', 'shared', 'button')
        self.assertIsNotNone(locks.acquire('ashell', 'shared', 'producer'))
        self.assertIsNotNone(locks.acquire('mirsa', 'replaced-inode', 'intent'))

    def test_bypass_lock_and_hostile_namespace_not_prevented(self):
        store = MockStore()
        # A hostile peer bypasses mock service. Do not claim immutable-add sandboxing.
        store.namespace['old'] = Item('hostile', 'changed')
        self.assertEqual(store.startup_selection(), 'UNSUPPORTED')
        self.assertNotEqual(store.namespace['old'].value, 'prior-bytes')

    def test_crash_reports_read_only_never_purge_pending(self):
        for phase in ('PREPARED', 'ISSUED', 'UNCERTAIN', 'DENIED'):
            store = MockStore(); store.add_immutable('orphan', Item('tx', 'candidate'))
            before = copy.deepcopy(store)
            self.assertEqual(launch_report(journal(phase=phase), store), 'REVIEW_REQUIRED_NO_SELECTION')
            self.assertEqual(store, before)
            self.assertIn('orphan', store.quarantined_labels())

    def test_journal_strict_negatives_and_read_only(self):
        variants = [b'', b'x'*1025, b'{}', journal(v=True), journal(v=2),
                    journal(candidate='old'), journal(phase='ACCEPTED'), journal(tx='a/b'),
                    journal(unknown=1), journal()+b' ', b'[]', b'{"v":1,"v":1}']
        variants += [journal()[:n] for n in range(len(journal()))]
        for raw in variants:
            store = MockStore(); before = copy.deepcopy(store)
            self.assertEqual(launch_report(raw, store), 'INVALID_UNTRUSTED_JOURNAL_NO_SELECTION')
            self.assertEqual(store, before)

    def test_wellformed_forged_journal_never_authority(self):
        store = MockStore()
        self.assertEqual(launch_report(journal(tx='forged', prior=None), store),
                         'REVIEW_REQUIRED_NO_SELECTION')
        self.assertEqual(store.startup_selection(), 'UNSUPPORTED')

    def test_tombstone_rollback_and_loss_not_self_authenticating(self):
        new, rolled, lost = (2, ('revoked-key',)), (1, ()), (0, ())
        for snapshot in (new, rolled, lost):
            self.assertEqual(tombstone_diagnostic(snapshot),
                             'UNSUPPORTED_NO_AUTHENTICATED_DURABLE_FENCE')
        self.assertEqual(tombstone_diagnostic(rolled, synthetic_external_floor=2),
                         'ROLLBACK_DETECTED_IN_MODEL')
        # A rollbackable alleged floor offers no help. Even equal floor cannot authorize.
        self.assertEqual(tombstone_diagnostic(rolled, synthetic_external_floor=1),
                         'UNSUPPORTED_NO_AUTHENTICATED_DURABLE_FENCE')

    def test_tombstone_corruption_bounds(self):
        for value in ((True, ()), (-1, ()), (2**64, ()), (1, ('x','x')),
                      (1, ('bad/path',)), (1, tuple(str(i) for i in range(65))), None):
            self.assertEqual(tombstone_diagnostic(value), 'INVALID')

    def test_tombstone_write_success_error_and_restart_are_not_commit(self):
        store = MockStore(); prior = store.namespace['old']
        for actual in (False, True):
            if actual: store.tombstone = (1, ('revoked-key',))
            # Error or success callback does not bind storage to lifecycle/future restart.
            self.assertEqual(tombstone_diagnostic(store.tombstone),
                             'UNSUPPORTED_NO_AUTHENTICATED_DURABLE_FENCE')
            self.assertEqual(store.namespace['old'], prior)
            self.assertEqual(store.startup_selection(), 'UNSUPPORTED')


if __name__ == '__main__':
    unittest.main()
