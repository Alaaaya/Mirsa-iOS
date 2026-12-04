import copy
import itertools
import unittest
from model import (FakeKeychain, Fault, BoundaryView, enroll, proposed_resolve,
                   checked_report, proposed_launch, proposed_revoke, proposed_cleanup,
                   record, digest)


def baseline(n=1):
    k = FakeKeychain()
    for _ in range(n):
        enroll(k)
    k.calls = 0
    k.trace.clear()
    return k


class Evaluation(unittest.TestCase):
    def test_counterexample_first_old10_new11(self):
        for fault in ('lock-error-after', 'lock-success-after', 'kill-after'):
            k = baseline(10)
            k.fault = (4, fault)
            g, status, selected = enroll(k)
            self.assertEqual((g, selected), (11, 11))
            self.assertIn(('cred', 10), k.items)
            view = BoundaryView(old=10, active=10)
            view.uncertain(g)
            self.assertEqual(view.launch(k), 10)
            self.assertEqual(view.quarantined, {11})

    def test_all_calls_all_before_after_faults_two_three_generations(self):
        for n, call, mode in itertools.product((1, 2), range(1, 5),
                ('kill-before', 'kill-after', 'deny-before', 'error-after',
                 'lock-error-after', 'lock-success-after')):
            with self.subTest(n=n, call=call, mode=mode):
                k = baseline(n)
                old = copy.deepcopy(k.items[('cred', n)])
                k.fault = (call, mode)
                g, _, _ = enroll(k)
                self.assertEqual(k.items[('cred', n)], old)
                view = BoundaryView(old=n, active=n)
                view.uncertain(g)
                snap = copy.deepcopy(k.items)
                self.assertEqual(view.launch(k), n)
                self.assertEqual(snap, k.items)
                self.assertIn(g, view.quarantined)
                if call == 4 and mode in ('kill-after', 'error-after',
                                         'lock-error-after', 'lock-success-after'):
                    self.assertEqual(proposed_resolve(k), g)

    def test_exhaustive_record_presence_two_three_generations(self):
        # Every cred/verified/commit subset for each of 2 and 3 generations.
        for n in (2, 3):
            original = baseline(n)
            keys = [(kind, g) for g in range(1, n+1)
                    for kind in ('cred', 'verified', 'commit')]
            for bits in itertools.product((False, True), repeat=len(keys)):
                k = FakeKeychain(items={key: copy.deepcopy(original.items[key])
                                        for key, keep in zip(keys, bits) if keep})
                selected = proposed_resolve(k)
                expected = max([g for g in range(1, n+1)
                                if ('cred', g) in k.items and ('commit', g) in k.items],
                               default=None)
                self.assertEqual(selected, expected)
                v = BoundaryView()
                before = copy.deepcopy(k.items)
                self.assertEqual(v.launch(k), 1)
                self.assertEqual(k.items, before)

    def test_exhaustive_bad_hash_and_revoke_combinations(self):
        for n in (2, 3):
            for corrupt in itertools.product((False, True), repeat=n):
                for t in range(n+2):
                    k = baseline(n)
                    for g, bad in enumerate(corrupt, 1):
                        if bad:
                            k.items[('cred', g)]['checksum'] = 'bad'
                    if t:
                        k.items[('revoke', t)] = record(fingerprints=())
                    expected = max([g for g in range(1, n+1)
                                    if not corrupt[g-1] and g > t], default=None)
                    self.assertEqual(proposed_resolve(k), expected)
                    if corrupt[-1] or t >= n:
                        self.assertEqual(checked_report(k), 'CORRUPT_OR_REVOKED_TOP_NO_FALLBACK')

    def test_resolver_omitted_verified_session_prev_binding(self):
        mutations = (
            lambda k: k.items.pop(('verified', 2)),
            lambda k: k.items[('verified', 2)].update(session='other'),
            lambda k: k.items[('verified', 2)].update(hash='bad'),
            lambda k: k.items[('commit', 2)].update(prev=0))
        for mutation in mutations:
            k = baseline(2)
            mutation(k)
            self.assertEqual(proposed_resolve(k), 2)
            self.assertNotEqual(checked_report(k), 'CONSISTENT_BUT_LIFECYCLE_AUTHORITY_UNPROVEN')

    def test_malformed_highest_silent_downgrade_is_unsafe(self):
        for kind, field in (('cred', 'checksum'), ('commit', 'hash')):
            k = baseline(3)
            k.items[(kind, 3)][field] = 'bad'
            self.assertEqual(proposed_resolve(k), 2)
            self.assertEqual(checked_report(k), 'CORRUPT_OR_REVOKED_TOP_NO_FALLBACK')

    def test_launch_autocommit_unsafe_after_crash(self):
        k = baseline()
        k.fault = (4, 'kill-before')
        enroll(k)
        self.assertEqual(proposed_resolve(k), 1)
        k.fault = None
        self.assertEqual(proposed_launch(k), 2)
        view = BoundaryView()
        view.uncertain(2)
        self.assertEqual(view.launch(k), 1)

    def test_launch_expiry_deletion_conflicts_quarantine(self):
        k = baseline()
        k.fault = (4, 'kill-before')
        enroll(k)
        k.fault = None
        view = BoundaryView()
        view.uncertain(2)
        snap = copy.deepcopy(k.items)
        view.launch(k)
        self.assertEqual(k.items, snap)
        proposed_launch(k, now=1000)
        self.assertNotIn(('cred', 2), k.items)
        self.assertIn(2, view.quarantined)

    def test_clock_rollback_reopens_window(self):
        k = baseline()
        k.fault = (4, 'kill-before')
        enroll(k, now=100)
        k.fault = None
        # Real elapsed time is not available to this algorithm. Rolled-back NOW
        # can make an arbitrarily old record appear 1 second old.
        self.assertEqual(proposed_launch(k, now=101), 2)

    def test_attributes_and_add_collision_stop(self):
        k = baseline()
        for value in k.items.values():
            self.assertEqual(value['accessible'], 'AfterFirstUnlockThisDeviceOnly')
            self.assertIs(value['sync'], False)
        snap = copy.deepcopy(k.items)
        with self.assertRaisesRegex(Fault, 'duplicate-STOP'):
            k.call('add', ('cred', 1), record(other='bad'))
        self.assertEqual(k.items, snap)

    def test_revoke_every_call_fault_and_no_retry(self):
        for n in (2, 3):
            for call in range(1, n+2):
                for mode in ('kill-before', 'kill-after', 'lock-error-after', 'deny-before'):
                    k = baseline(n)
                    k.fault = (call, mode)
                    result = proposed_revoke(k, n)
                    self.assertIn(result, ('REVOKE_NOT_CONFIRMED', 'REVOKE_CLEANUP_UNCERTAIN'))
                    self.assertEqual(k.trace.count(('add', ('revoke', n))), 1)
                    if ('revoke', n) in k.items:
                        self.assertIsNone(proposed_resolve(k))

    def test_revoke_fingerprint_and_late_higher_writer(self):
        k = baseline(2)
        k.items[('revoke', 2)] = record(fingerprints=('fp',))
        # Stale already-issued writer with a different fingerprint outruns t.
        c = record(pair='synthetic-pair', key='synthetic-key', fingerprint='other',
                   checksum=digest('synthetic-pair|synthetic-key'))
        h = digest(repr(sorted(c.items())))
        k.items[('cred', 3)] = c
        k.items[('commit', 3)] = record(g=3, hash=h, prev=2)
        self.assertEqual(proposed_resolve(k), 3)
        k.items[('cred', 3)]['fingerprint'] = 'fp'
        k.items[('commit', 3)]['hash'] = digest(repr(sorted(k.items[('cred', 3)].items())))
        self.assertIsNone(proposed_resolve(k))

    def test_counter_namespace_tombstone_rollback(self):
        k = baseline(2)
        snapshot = copy.deepcopy(k.items)
        k.items[('revoke', 2)] = record(fingerprints=('fp',))
        self.assertIsNone(proposed_resolve(k))
        k.items = snapshot  # Model rollback/loss, NOT a claim iOS permits it.
        self.assertEqual(proposed_resolve(k), 2)
        self.assertEqual(checked_report(k), 'CONSISTENT_BUT_LIFECYCLE_AUTHORITY_UNPROVEN')

    def test_cleanup_order_retention_and_every_fault(self):
        k = baseline(3)
        snap = copy.deepcopy(k.items)
        proposed_cleanup(k, 3)
        self.assertEqual(k.items, snap)
        proposed_cleanup(k, 3, True)
        self.assertEqual(k.trace, [('delete', ('commit', 1)),
                                   ('delete', ('verified', 1)), ('delete', ('cred', 1))])
        self.assertIn(('cred', 2), k.items)
        self.assertIn(('cred', 3), k.items)
        self.assertEqual(checked_report(k), 'LINEAGE_OR_VERIFIED_MISSING')
        for call, mode in itertools.product(range(1, 4), ('kill-before', 'kill-after')):
            k = baseline(3)
            k.fault = (call, mode)
            with self.assertRaises(Fault):
                proposed_cleanup(k, 3, True)
            self.assertIn(('cred', 2), k.items)
            self.assertIn(('cred', 3), k.items)
            if ('cred', 1) not in k.items:
                self.assertNotIn(('commit', 1), k.items)

    def test_toctou_selection_does_not_fence_use(self):
        k = baseline(2)
        selected = proposed_resolve(k)
        k.items[('revoke', 2)] = record(fingerprints=('fp',))
        self.assertEqual(selected, 2)  # Stale caller can still retain the label.
        self.assertIsNone(proposed_resolve(k))

    def test_distinct_inode_and_duplicate_race_not_serialized(self):
        # Reuse the already-reviewed explicit mock lease limits, no real flock.
        import importlib.util
        from pathlib import Path
        path = Path(__file__).resolve().parent.parent / 'native-storage-proposal-offline/proposal.py'
        spec = importlib.util.spec_from_file_location('previous_proposal', path)
        import sys
        m = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = m
        spec.loader.exec_module(m)
        locks = m.MockLocks()
        self.assertIsNotNone(locks.acquire('container-a', 'inode-a', 'one'))
        self.assertIsNotNone(locks.acquire('container-b', 'inode-a', 'two'))
        self.assertIsNotNone(locks.acquire('container-a', 'replacement', 'three'))
        k = baseline()
        k.call('add', ('cred', 2), record(test='writer-one'))
        with self.assertRaises(Fault):
            k.call('add', ('cred', 2), record(test='writer-two'))

    def test_normal_proven_success_no_second_tap(self):
        v = BoundaryView()
        self.assertEqual(v.normal_proven_success(2), 'UNSUPPORTED')
        self.assertEqual(v.active, 1)
        self.assertEqual(v.normal_proven_success(2, externally_proven=True),
                         'ACCEPTED_WITHOUT_SECOND_TAP')
        self.assertEqual(v.active, 2)




class RevisedApproval(unittest.TestCase):
    def select(self, k, old=1, candidate=2, **changes):
        from model import approved_selection
        args = dict(authenticated=True, durable_fence=True,
                    exclusive_owner=True, use_fenced=True)
        args.update(changes)
        return approved_selection(k, old, candidate, **args)

    def test_valid_persisted_commit_wins_despite_callback_lock_or_death(self):
        for mode in ('lock-error-after', 'lock-success-after', 'kill-after', 'error-after'):
            k = baseline(10)
            k.fault = (4, mode)
            enroll(k)
            self.assertEqual(self.select(k, 10, 11), 11)

    def test_missing_invalid_commit_retains_only_valid_unrevoked_prior(self):
        for fault in ('kill-before', 'deny-before'):
            k = baseline()
            k.fault = (4, fault)
            enroll(k)
            self.assertEqual(self.select(k), 1)
        for target, field in (('commit', 'hash'), ('cred', 'checksum'),
                              ('verified', 'session'), ('verified', 'hash'),
                              ('commit', 'prev')):
            k = baseline(2)
            k.items[(target, 2)][field] = 'invalid'
            self.assertEqual(self.select(k), 1)
            k.items[('revoke', 1)] = record(fingerprints=())
            self.assertIsNone(self.select(k))

    def test_all_enrollment_fault_points_revised_selection(self):
        for n, call, mode in itertools.product((1, 2), range(1, 5),
                ('kill-before', 'kill-after', 'deny-before', 'error-after',
                 'lock-error-after', 'lock-success-after')):
            k = baseline(n)
            k.fault = (call, mode)
            enroll(k)
            expected = n+1 if ('commit', n+1) in k.items else n
            self.assertEqual(self.select(k, n, n+1), expected)

    def test_missing_authority_or_fences_never_authorized_by_hash(self):
        k = baseline(2)
        for flag in ('authenticated', 'durable_fence', 'exclusive_owner', 'use_fenced'):
            self.assertEqual(self.select(k, **{flag: False}), 'UNSUPPORTED_NO_AUTHORITY')

    def test_revoked_prior_never_resurrected_and_fingerprint_fence(self):
        k = baseline(2)
        k.items[('revoke', 1)] = record(fingerprints=())
        self.assertEqual(self.select(k), 2)
        k.items[('commit', 2)]['hash'] = 'bad'
        self.assertIsNone(self.select(k))
        k = baseline(2)
        k.items[('revoke', 1)] = record(fingerprints=('fp',))
        self.assertIsNone(self.select(k))

    def test_unexpected_higher_and_broken_lineage_no_arbitrary_downgrade(self):
        k = baseline(3)
        self.assertEqual(self.select(k), 'AMBIGUOUS_HIGHER_COMMIT')
        k = baseline(2)
        k.items[('commit', 1)]['hash'] = 'bad'
        self.assertIsNone(self.select(k))
        k.items[('revoke', 3)] = {'fingerprints': 'bad'}
        self.assertEqual(self.select(k), 'AMBIGUOUS_REVOKE')

    def test_discard_pending_no_autocommit_at_any_age(self):
        from model import discard_uncommitted_pending
        for now in (100, 101, 999, 1000, -1):
            k = baseline()
            k.fault = (4, 'kill-before')
            enroll(k, now=now)
            k.fault = None
            k.trace.clear()
            self.assertEqual(discard_uncommitted_pending(k, 2), 'DISCARDED_NO_ACTIVATION')
            self.assertEqual(self.select(k), 1)
            self.assertNotIn(('commit', 2), k.items)
            self.assertTrue(all(op == 'delete' for op, _ in k.trace))

    def test_discard_faults_nonactivating_no_automatic_retry(self):
        from model import discard_uncommitted_pending
        for call, mode in itertools.product((1, 2), ('kill-before', 'kill-after', 'deny-before')):
            k = baseline()
            k.fault = (4, 'kill-before')
            enroll(k)
            k.calls = 0
            k.trace.clear()
            k.fault = (call, mode)
            self.assertEqual(discard_uncommitted_pending(k, 2), 'DISCARD_INCOMPLETE_NO_ACTIVATION')
            self.assertEqual(self.select(k), 1)
            self.assertNotIn(('commit', 2), k.items)
            self.assertLessEqual(len(k.trace), 2)

    def test_discard_never_erases_existing_invalid_or_valid_commit(self):
        from model import discard_uncommitted_pending
        for bad in (False, True):
            k = baseline(2)
            if bad:
                k.items[('commit', 2)]['hash'] = 'bad'
            snap = copy.deepcopy(k.items)
            discard_uncommitted_pending(k, 2)
            self.assertEqual(k.items, snap)

    def test_fenced_use_must_include_revoke_recheck(self):
        k = baseline(2)
        self.assertEqual(self.select(k), 2)
        k.items[('revoke', 2)] = record(fingerprints=('fp',))
        self.assertIsNone(self.select(k))
        self.assertEqual(self.select(k, use_fenced=False), 'UNSUPPORTED_NO_AUTHORITY')


    def test_invalid_timestamp_and_ancestor_hash_rejected(self):
        for value in (None, True, 'yesterday', -1, 2**64):
            k = baseline(2)
            k.items[('verified', 2)]['time'] = value
            self.assertEqual(self.select(k), 1)
        k = baseline(2)
        k.items[('commit', 1)]['hash'] = 'corrupted-ancestor'
        self.assertIsNone(self.select(k))


if __name__ == '__main__':
    unittest.main()
