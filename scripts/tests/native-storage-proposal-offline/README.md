Storage proposal adversarial evaluation, synthetic only

Normative offline design84ecd9dc. stdlib dataclasses/json/re only. No real Keychain, file, lock, journal, route, identity, certificate, crypto or secret adapter. Public mock constructors are NOT capability constructors. No synthetic evidence may feed production. Prior15-recovery/12-composition suite unchanged.

The tests show a counterexample to atomic active pointer as lifecycle commit: hidden transient lock and no-lock yield identical observations. unsafe_atomic_pointer_update explicitly replaces pointer and remains outside safe enrollment flow. Old object survives but old POINTER does not, which violates preservation if that primitive were used for enrollment. Tests do not assert that as safe. All startup/promotion selection stays UNSUPPORTED.

Mock immutable namespace is one map for old/new IDs, so prior collision rejects. A hostile writer directly changing the map demonstrates lack of sandboxing, not protection. Mock leases serialize only cooperating writers on identical domain+inode. Separate container/replaced inode yields a second owner. No real flock/shared-inode/access-group proof. Mock serial issuance is NOT durable persistent fencing.

Journal canonical bytes are limited and parsed without executing anything. Strict schema/duplicate/type/label/version checks reject malformed bytes; even valid forged journal cannot authorize. Launch reporting is read-only with no orphan purge or implicit recovery. read-only label/immutable file flags are not trusted primitives. No physical deletion or fresh-install cleanup implemented.

Tombstone tests demonstrate valid older counters and lost tombstone cannot self-authenticate; an invented external high-water floor is labeled synthetic and can only diagnose modeled rollback. Equal floor never authorizes. No actual protected monotonic floor, uninstall persistence, atomic tombstone+delete, restart fence, denied-review fence or linearization mechanism is claimed. A stale callback remains unable to promote even if storage changed.

Current identity/challenge work is NOT implemented in this storage scope. Synthetic Item labels and journal identifiers carry no routing authority. No UI changes or recurring second tap. Public API source compilation is not attempted because no real adapter is warranted before solving the open design gates. 015cdc25 remains disconnected. No device/probe/auth/CI dispatch/push/merge/publish/activation.
