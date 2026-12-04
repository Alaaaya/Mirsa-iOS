Native automatic handoff v4 frozen contract candidate

Scope and changed authority

This document supersedes v3 HUMAN comparison for the separately authorized
automatic route only. V3 framing fixtures stay framing-only and unchanged.
V4 is a new domain and rejects v3 bytes. No fingerprint, blanket file import,
URL, clipboard, Documents, IPA resource secret or silent legacy fallback.
Runtime transfer and refresh remain disabled until independent review and
all capability evidence gates pass. Compile-only is not regression clearance.

Trust assumption

The preexisting intended pairing and its authorized private-container
administrators are trusted. An adversary with equivalent paired container
administration is excluded explicitly. This authenticates possession of that
OS-mediated capability, not the a-Shell executable or physical co-location.
Ordinary malicious sandbox apps, scheme hijackers, remote peers supplying
their own records, malformed files, stale transactions, concurrency and crashes
are in scope. Newly imported pairing bytes cannot grant channel authority.

Capabilities and ordering

Actual running Mirsa must first obtain independently trusted exact signed
identity evidence for main executable, bundle ID, team, application identifier,
extension inventory, groups and current signing certificate authority.
Info.plist strings, a self-asserted payload, a bundle ID lookup and possession of
a container are not evidence. Unavailable validation returns NOT_CONFIGURED.

Producer uses ONLY an already authenticated pinned session selected from the
existing trusted pairing. Before private access, and again immediately before
publication, read nonempty LIVE RSD UniqueDeviceID from THAT SAME session and
require byte-for-byte equality to saved peer.udid. No cached session UDID or
new session substitution. Revalidate the independently trusted installed signed
target against the expected identity, not names alone. Typed capability tokens
are transaction- and session-bound, not booleans from untrusted JSON.

HouseArrest response must be a dictionary with exactly Status=Complete and no
Error or other fields before constructing AFC. Failure or malformed response
has zero AFC operations. Exact response compatibility requires evidence;
unsupported status must fail closed, not be guessed as success.

Only authenticated VendContainer of the exact authorized target may reach
Library/Application Support/MirsaNativeRefresh/v4. Library directory and
request must be created by native app, not producer. No Documents fallback.
Local native storage must enforce root-relative no-follow, regular files,
owner, link-count, complete protection, no-backup and size bounds on handles.
Do not assume AFC supplies these guarantees or atomic no-replace. An explicit
verified filesystem capability must cover bounded reads, authenticated target,
exclusive publication and unchanged-request recheck. Until evidence exists,
the concrete runtime channel factory returns NOT_CONFIGURED.

Pending and atomicity

One unlocked device-only nonsynchronizing Keychain item contains active state,
pending key/nonce/request/generation, replay history and revision. Pending
private material never enters files or request JSON. Serialize all operations
through one owner; forbid cross-process writers until an OS-coordinated
equivalent atomic transaction is evidenced. Maintain state in one checked
SecItemUpdate, not separate consume/activate operations. Checked success is
the only authority to expose imported credentials. Failed writes preserve
the previous committed active state and may not activate an in-memory candidate.
On restart invalidate pending before accepting input. A failed invalidation
blocks receiving. Never promote an inbox after a crash or retry automatically.
History size exhaustion fails closed rather than forgetting consumed IDs.
Rejects never replace credentials. Expiry is checked after every await and
before commit, with a monotonic deadline in addition to UTC. Locked device,
cancel, generation rotation, channel loss or uncertain commit blocks activation.
A committed transaction is consumed even if later ciphertext cleanup fails.
Failed deletion is reported as retained ciphertext, not assumed success.

Wire and crypto

Use maintained CryptoKit on native and cryptography on producer, X25519,
HKDF-SHA256 and AES-256-GCM. No custom curve or cipher implementation.
Reject malformed/noncanonical encodings and points per the maintained primitive,
including failed exchange or all-zero shared secret. Required Ed25519 public
keys must have validated encoding and nonweak/subgroup semantics through an
audited library; byte length alone is not validation.

Canonical V4 wire is a bounded length-framed binary sequence, no JSON ambiguity.
Every field is unsigned 32-bit big-endian length followed by exact bytes.
Integers inside a field are exactly unsigned 64-bit big-endian.
There are no optional fields, unknown fields, trailing bytes or nesting.
Identifier strings use ASCII grammar from v3, device ID is ASCII alphanumeric
or hyphen, nonempty and at most 128 bytes. Hashes/keys/nonces are raw bytes.
All decoded allocation bounds must be checked before allocation.

Request fields in exact order are domain MirsaNativeRefresh/v4/request,
version integer 4, request ID 32 bytes, generation integer, random challenge
32 bytes, receiver X25519 public 32 bytes, created UTC, expires UTC,
producer authority identifier 32-byte digest, target identity digest 32 bytes.
Request at most 4096 bytes, lifetime at most 600 seconds.
Producer authority is an independently provisioned trusted-pairing capability
identifier, not an arbitrary sender label. Native obtains it only through the
reviewed protected channel trust model. Missing authority is NOT_CONFIGURED.

AAD is a framed sequence domain MirsaNativeRefresh/v4/aad, exact request bytes,
producer ephemeral X25519 public key, authenticated device ID, exact installed
identity digest, producer capability digest. Require all repeated bindings equal
the pending request and independently validated capabilities. HKDF salt is
request ID; info is framed domain MirsaNativeRefresh/v4/key and SHA256(AAD).
AEAD nonce is fresh 12 random bytes, tag is 16 bytes.
Envelope is framed domain MirsaNativeRefresh/v4/envelope, AAD, nonce,
ciphertext, tag. Envelope at most 524288 bytes, plaintext at most 262144.
Recipient key substitution, identity/device/generation/expiry changes or
cross-version reuse must be rejected before live peer use or commit.

Typed plaintext fields in exact order are domain MirsaNativeRefresh/v4/payload,
exact request ID, generation, exact challenge, authenticated device ID,
producer capability digest, target identity digest, raw pairing plist,
certificate DER, private key PKCS8 DER, exact account identifier.
No Apple session, tokens, cookies, password or supplementary dictionary.
Pairing raw plist must be bounded and validated before permissive conversion.
Require exact trusted schema, derive Ed25519 public from seed, validate nonweak
peer public key, peer.udid exact live identity. Reject persisted empty peerIRK;
omit only if originally absent and protocol-compatible. Unsupported schema
blocks import. Certificate DER/private RSA key must match and satisfy existing
strict certificate and Apple authority gates, not a replacement weak verifier.
Certificate chain/signing authorization must be independently validated.
A syntactically valid payload or matching private key alone grants no authority.

Commit gates

Channel, session, signed identity and filesystem guarantees remain required
through completion. Validate raw typed pairing and certificate/key in memory,
then a restricted one-shot imported-peer verifier may prove possession bound to
the transcript ID. That is an additional check, not the trust anchor.
Nonce poisoning and no second RPC after failure/cancellation remain unchanged.
Never call generic legacy parsing, ensureSession, signing or installation.
Only complete typed validation plus same-generation capability rechecks and
successful single-state atomic commit make imported credentials available.
Refresh remains separately disabled until exact signing/install verification.

Offline acceptance and device plan

Test real boundary adapters with absent/malformed/error HouseArrest responses,
missing or mismatched live IDs causing zero private access/write, wrong signed
target, changed session, substituted keys/device/authority, stale and reordered
requests, expiry, concurrent rotation, crashes before/after Keychain update,
write failures, replay and retained ciphertext after cleanup failure.
Use independent cross-language TYPED valid/mutation fixtures, not the old
framing-only fixture. Synthetic certificate authority fixtures cannot clear
Apple production authority. Unavailable capability mocks must never activate.

Bounded FUTURE device-test plan requires separate approval for EACH stage.
Stage A is read-only and uses only existing trusted pairing. Read live RSD ID,
compare saved peer, inspect exact-target signed identity evidence, send one
VendContainer request with strict response validation, AFC metadata reads only
for root and Library. No file contents, keys, writes, installation, auth,
new pairing, fallback or secret transfer. Stop at first missing capability.
Record only redacted capability outcomes. Close session; no created data to
delete. Success proves availability only.

Stage B is NOT authorized by Stage A. Before requesting approval enumerate exact
signed target, validated authority, approved bytes and paths, request lifetime,
one-use commit, transferred pairing/certificate/private-key scope, cleanup
outcomes and rollback boundary. No account session export. Secret transfer and
installation are separate approvals. No automatic retry, revocation, uninstall,
portal action or fallback. Retained encrypted files require explicit disclosure;
never claim secure erasure. Runtime remains disabled before reviewed evidence.
