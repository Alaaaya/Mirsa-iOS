"""Secret-free preservation model. No adapter, authority mint, or promotion path.

All values are synthetic labels. Dict/set operations model individual events,
NOT atomic Keychain transactions or persistent revocation/exclusive-owner proof.
"""
from dataclasses import dataclass, field


@dataclass
class Disk:
    prior: tuple | None = ('old-version', 'synthetic-old-bytes')
    candidates: dict = field(default_factory=dict)
    markers: dict = field(default_factory=dict)
    ambiguous: bool = False


class Model:
    def __init__(self, disk=None):
        self.disk = disk if disk is not None else Disk()
        self.phase = 'IDLE'
        self.lifecycle = 'UNKNOWN'
        self.tx = None
        self.version = None
        self.token = False
        self.denied = set()  # process-local only, NOT a persistent fence
        self.revoked = False  # likewise, deliberately NOT a durable fence
        self.issue_count = 0

    def prepare(self, tx, version, *, explicit_tap, lifecycle='FOREGROUND'):
        if (not explicit_tap or lifecycle != 'FOREGROUND' or self.phase != 'IDLE'
                or self.revoked or tx in self.denied
                or version in self.disk.candidates
                or (self.disk.prior is not None and version == self.disk.prior[0])):
            return 'STOP'
        self.tx, self.version = tx, version
        self.lifecycle, self.token, self.phase = lifecycle, True, 'PREPARED'
        return 'PREPARED'

    def cancel(self):
        self.token = False
        if self.phase == 'PREPARED':
            self.phase = 'CANCELLED_BEFORE_ISSUE'
        elif self.phase in ('SAVING', 'KNOWN_CANDIDATE_COMMITTED'):
            self.phase = 'UNCERTAIN'

    def observe_lifecycle(self, state):
        self.lifecycle = state
        if state != 'FOREGROUND':
            self.cancel()

    def issue(self):
        if (self.phase != 'PREPARED' or not self.token
                or self.lifecycle != 'FOREGROUND' or self.revoked):
            return 'STOP'
        self.token = False
        self.phase = 'SAVING'
        self.issue_count += 1
        return 'ISSUED'

    def actual_write(self, *, bytes_label='synthetic-new-bytes'):
        # Independent of callback/lifecycle. A write already issued can finish late.
        if self.issue_count != 1 or self.version in self.disk.candidates:
            return 'STOP'
        self.disk.candidates[self.version] = (self.tx, bytes_label)
        return 'WRITTEN'

    def write_marker(self, kind):
        # Success-looking durable metadata is deliberately NOT acceptance evidence.
        self.disk.markers[kind] = (self.tx, self.version)

    def callback(self, *, success, continuity='UNKNOWN'):
        if self.phase != 'SAVING':
            return 'IGNORED_LATE_CALLBACK'
        if (success and continuity == 'PROVEN_FOR_MODEL'
                and self.lifecycle == 'FOREGROUND' and not self.revoked
                and self.tx not in self.denied
                and self.disk.candidates.get(self.version, (None,))[0] == self.tx):
            self.phase = 'KNOWN_CANDIDATE_COMMITTED'
        else:
            self.phase = 'UNCERTAIN'
        return self.phase  # candidate persistence result, NEVER activation

    def deny_review(self):
        self.denied.add(self.tx)
        self.token = False
        self.phase = 'DENIED'

    def revoke(self):
        self.revoked = True
        self.token = False
        self.phase = 'REVOKED_LOCAL_ONLY'

    def review(self, *, explicit, tx, version):
        if (not explicit or self.lifecycle != 'FOREGROUND' or self.revoked
                or tx in self.denied or tx != self.tx or version != self.version):
            return 'STOP'
        # Even explicit review cannot implement the missing promotion mechanism.
        return 'UNSUPPORTED'

    def promote(self):
        return 'UNSUPPORTED'

    def startup_selection(self):
        # No newest/date/index/acceptance-marker fallback, even after known callback.
        return 'UNSUPPORTED'

    def restart(self):
        # Volatile denial/revocation intentionally lost: no claim of durable fences.
        return Model(self.disk)
