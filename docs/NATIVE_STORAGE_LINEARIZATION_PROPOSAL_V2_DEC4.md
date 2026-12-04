Native storage/ownership/journal proposal v2, OFFLINE ONLY

Base7bf23acc. Scope is secret-free mock storage, ownership, tombstone and journal adversarial tests. No Apple API calls, filesystem adapters, production constructors, UI edits or credentials. 015cdc25 remains disconnected. Existing runtime/baseline unchanged.

Concrete linearization result

A single-item atomic active-pointer update orders pointer bytes, not lifecycle events or other items. Consider trace A: candidate added, pointer update issued, pointer written, success callback, observed foreground. Trace B: same events with a transient unobserved hardware lock during update. With AfterFirstUnlockThisDeviceOnly and no additional trusted evidence, both have identical visible memory and storage. The approved rule requires uncertainty in B. Any algorithm over these observations must therefore refuse to infer trusted acceptance in A as well; callback, foreground readback, journal, generation counter and acceptance marker cannot distinguish the traces. A fake adapter injecting continuous-lifecycle truth is not a production solution. We will test this indistinguishability explicitly rather than call pointer-update an accepted commit point.

Safe implementable mock boundary

One immutable namespace maps exact version labels to bounded secret-free objects. Prior and candidate share that namespace; add-existing always rejects, including accepted prior ID. Candidate writes never replace prior or active pointer. Logical quarantine is the default for ANY non-prior object, including orphan pending objects. Pending.gen read-only or immutable attributes are simulated labels only, not prevention of hostile mutation. No blanket orphan purge. State-file protection CompleteUntilFirstUserAuthentication is not a proof of physical lifecycle continuity or atomic multi-item storage. Model pointer-update is an explicitly UNSAFE comparison primitive used only to exhibit the proposed failure, never called by preservation flow.

A tiny bounded canonical journal records relationship, transaction, prior/candidate label and phase. Treat every field as untrusted, not authority. Decode strictly rejects duplicate JSON keys, unknown/missing fields, noncanonical bytes, unsupported version/phase, invalid bounded labels, same prior/candidate ID, malformed types and oversized input. Journal has no secret payload. Launch-report is read-only and returns review required/unsupported. No repair, mutation, retry, deletion or startup selection. A well-formed journal remains forgeable and is not genuine install evidence or commit authority.

Mock lock service grants a lease on a specified DOMAIN+INODE, issues unique monotonically changing process-local serials, and releases on modeled process crash. Same domain/inode serializes cooperative writers; separate container domains or different inodes allow concurrent holders and demonstrate the limitation. Path alias, replacement inode, omitted lock and stale owner are attacks, not solved by flock alone. Real native button/Intent cross-process shared access-group/container/inode proof remains OPEN. a-Shell lock cannot imply a shared lock with Mirsa. Nothing uses os.flock or opens a real lock file.

Revocation/tombstone proposal evaluation

Mock tombstone contains revision plus exact revoked fingerprints. Stale callback is checked against exact selected snapshot by caller, but that is not durable fencing. We model uncertain tombstone write, write-then-error, rollback to an older valid snapshot and tombstone loss. With an independently provisioned trusted high-water floor, lower revision can be detected, but such a floor is NOT available here, cannot be supplied by caller or journal as real authority, and cannot be implemented by storing another rollbackable counter next to it. Without it verdict is UNSUPPORTED, even if disk counter looks monotonic. Unknown revocation fences stop promotion. Deny, unlink and review denial never authorize a late callback. No deletion is modeled as authorized unlink completion, no fresh-install wiping, no uninstall-survival claim. Tombstone-first then secret deletion is not an atomic transaction and does not solve rollback. Preserve prior credential bytes during failed/uncertain enrollment; revocation can prevent USE without physically deleting unrelated bytes.

Acceptance and proposed product boundary

All trusted promotion/startup-selection APIs remain UNSUPPORTED. Normal success requires no added second tap in this implementation because there IS NO enabled promotion flow. Do not ship a fail-closed model as an extra recurring-approval UX. A real mechanism satisfying lifecycle continuity and durable fencing must be reviewed first. If the only feasible mechanism changes the approved guarantee or UX, parent must raise that exact choice with Hark/Alaa before implementing any change. This document does not request or grant such change.

Identity/challenge scope

Any test target/challenge/hash is a synthetic bounded label. No real Lookup, misagent, VendContainer, own-CDHash, X25519 or recipient authority is inferred. Signature/parser/verifier work is separately owned; no custom stdlib cryptography added here. OS-private route, producer operation-specific EOF/extra-byte proof and independent native protected stable snapshot remain separate uncleared gates. No probe is read-only if it writes temporary state. No Files fallback.

Required adversarial evidence

Tests must show identical visible traces with and without unobserved lock, success callback does not authenticate continuity, pointer update does not preserve old pointer, immutable shared namespace rejects prior-ID collision, malicious pending marker stays quarantined, crashes retain old bytes, two lock domains/inodes allow two owners, stale leases cannot release replacement owners, revocation rollback/loss cannot self-authenticate, stale callback cannot undo denial, and journal read-only reports never mutate or select a candidate. Security claims are bounded to the mock. No real shared immutable-add, cross-process fencing, persistence/accessibility or crash atomicity is established.
