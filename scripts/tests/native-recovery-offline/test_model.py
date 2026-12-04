import itertools
import unittest
from model import Disk, Model


class Recovery(unittest.TestCase):
    def ready(self, prior=('old-version', 'synthetic-old-bytes')):
        m = Model(Disk(prior=prior))
        self.assertEqual(m.prepare('tx', 'new', explicit_tap=True), 'PREPARED')
        self.assertEqual(m.issue(), 'ISSUED')
        return m

    def invariant(self, m, prior=('old-version', 'synthetic-old-bytes')):
        self.assertEqual(m.disk.prior, prior)
        self.assertEqual(m.promote(), 'UNSUPPORTED')
        self.assertEqual(m.startup_selection(), 'UNSUPPORTED')
        self.assertEqual(m.restart().startup_selection(), 'UNSUPPORTED')

    def test_write_callback_lifecycle_matrix(self):
        for state, continuity, success, wrote in itertools.product(
                ('FOREGROUND', 'LOCKED', 'BACKGROUND', 'UNKNOWN'),
                ('UNKNOWN', 'BROKEN', 'PROVEN_FOR_MODEL'), (False, True), (False, True)):
            with self.subTest(state=state, continuity=continuity, success=success, wrote=wrote):
                m = self.ready()
                if wrote:
                    m.actual_write()
                m.observe_lifecycle(state)
                m.callback(success=success, continuity=continuity)
                for marker in ('index', 'acceptance', 'newest'):
                    m.write_marker(marker)
                self.invariant(m)
                if state != 'FOREGROUND' or continuity != 'PROVEN_FOR_MODEL':
                    self.assertNotEqual(m.phase, 'KNOWN_CANDIDATE_COMMITTED')

    def test_unobserved_transient_lock_success_is_not_trusted(self):
        m = self.ready()
        # Hardware lock is invisible to process. Current observed state stays foreground.
        m.actual_write()
        self.assertEqual(m.callback(success=True, continuity='UNKNOWN'), 'UNCERTAIN')
        m.write_marker('acceptance')
        self.invariant(m)

    def test_known_candidate_success_does_not_mean_promotion(self):
        m = self.ready(); m.actual_write()
        self.assertEqual(m.callback(success=True, continuity='PROVEN_FOR_MODEL'),
                         'KNOWN_CANDIDATE_COMMITTED')
        self.invariant(m)

    def test_crash_at_every_transition(self):
        for crash_at in range(6):
            m = Model()
            steps = [lambda: m.prepare('tx', 'new', explicit_tap=True), m.issue,
                     m.actual_write, lambda: m.write_marker('index'),
                     lambda: m.write_marker('acceptance'),
                     lambda: m.callback(success=True, continuity='UNKNOWN')]
            for step in steps[:crash_at + 1]:
                step()
            self.invariant(m.restart())

    def test_cancel_before_issue_no_write(self):
        m = Model(); m.prepare('tx', 'new', explicit_tap=True); m.cancel()
        self.assertEqual(m.issue(), 'STOP'); self.assertEqual(m.actual_write(), 'STOP')
        self.assertEqual(m.disk.candidates, {}); self.invariant(m)

    def test_cancel_after_issue_can_still_write(self):
        m = self.ready(); m.cancel()
        self.assertEqual(m.actual_write(), 'WRITTEN')
        self.assertEqual(m.callback(success=True), 'IGNORED_LATE_CALLBACK')
        self.invariant(m)

    def test_error_after_write_preserves_prior(self):
        m = self.ready(); m.actual_write(); m.callback(success=False)
        self.assertEqual(m.phase, 'UNCERTAIN'); self.invariant(m)

    def test_denial_wins_against_late_callback(self):
        m = self.ready(); m.deny_review(); m.actual_write()
        self.assertEqual(m.callback(success=True, continuity='PROVEN_FOR_MODEL'),
                         'IGNORED_LATE_CALLBACK')
        self.assertEqual(m.phase, 'DENIED'); self.invariant(m)

    def test_revocation_is_only_local_not_durable_proof(self):
        m = self.ready(); m.revoke(); m.actual_write()
        self.assertEqual(m.callback(success=True), 'IGNORED_LATE_CALLBACK')
        self.assertFalse(m.restart().revoked)
        self.invariant(m.restart())

    def test_namespace_ambiguity_never_selects_newest(self):
        m = self.ready(); m.actual_write(); m.disk.ambiguous = True
        m.disk.candidates['newer-looking'] = ('another-tx', 'other')
        m.write_marker('acceptance'); self.invariant(m)

    def test_empty_prior_remains_empty(self):
        m = self.ready(prior=None); m.actual_write(); m.write_marker('acceptance')
        self.invariant(m, prior=None)

    def test_review_is_specific_and_no_promotion_api(self):
        m = self.ready(); m.actual_write(); m.callback(success=False)
        for explicit, tx, version in ((False, 'tx', 'new'), (True, 'wrong', 'new'),
                                      (True, 'tx', 'substituted')):
            self.assertEqual(m.review(explicit=explicit, tx=tx, version=version), 'STOP')
        self.assertEqual(m.review(explicit=True, tx='tx', version='new'), 'UNSUPPORTED')
        m.deny_review()
        self.assertEqual(m.review(explicit=True, tx='tx', version='new'), 'STOP')
        self.invariant(m)

    def test_collision_no_overwrite(self):
        m = self.ready(); m.actual_write(); before = dict(m.disk.candidates)
        self.assertEqual(m.actual_write(bytes_label='replacement'), 'STOP')
        self.assertEqual(m.disk.candidates, before)

    def test_accepted_prior_id_collision_rejected(self):
        m = Model()
        self.assertEqual(m.prepare('tx', 'old-version', explicit_tap=True), 'STOP')
        self.assertEqual(m.issue(), 'STOP')
        self.assertEqual(m.actual_write(), 'STOP')
        self.assertEqual(m.disk.candidates, {})
        self.invariant(m)
        empty = Model(Disk(prior=None))
        self.assertEqual(empty.prepare('tx', 'old-version', explicit_tap=True), 'PREPARED')
        self.assertEqual(empty.issue(), 'ISSUED')
        self.assertEqual(empty.actual_write(), 'WRITTEN')
        self.invariant(empty, prior=None)

    def test_actor_is_not_crossprocess_owner(self):
        disk = Disk(); a = Model(disk); b = Model(disk)
        # Both can issue: the model exposes rather than pretends to solve fencing.
        for m, tx, version in ((a, 'txA', 'a'), (b, 'txB', 'b')):
            m.prepare(tx, version, explicit_tap=True); self.assertEqual(m.issue(), 'ISSUED')
            m.actual_write(); self.invariant(m)


if __name__ == '__main__':
    unittest.main()
