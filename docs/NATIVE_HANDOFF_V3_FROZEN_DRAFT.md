Native handoff v3 frozen draft, December 4 2026

Status and authority

This is a review candidate, NOT an implemented or approved secret-transfer path.
Owner approved human intended-device attestation. This v3 explicitly replaces
v2's prerequisite native independent physical-device UDID read. It does not
claim cryptographic physical co-location. v2 bytes and consumers are unchanged.
The comparison approves one exact transfer, not blanket trust for future imports.
No device run, Apple authentication, CSR, revocation, merge or publish is allowed.
Native refresh remains NOT_CONFIGURED until reviewed integration and offline
producer/consumer tests pass. Signing/install output verification remains a
separate mandatory gate. No encrypted file or successful AEAD grants authority.

Two stages

Stage A creates one explicit foreground receiving request and accepts one bounded
UNTRUSTED encrypted response into quarantine. No approval, active-credential
replacement, pairing activation, device connection, signing or installation
occurs in Stage A. Parsing and AEAD only prepare an in-memory comparison view.

Stage B requires independent complete-transcript displays on both apps and
foreground Mirsa tap «هاد جهازي». That tap means "I compared the full fingerprint
on aShell and Mirsa and this is my intended paired phone", not native proof of
physical same-phone identity. It authorizes exactly one memory-only verification
attempt of the imported peer against the transcript-bound expected device.
It does not authorize signing, installation, generic sessions or Apple auth.
Only after that verification and all identity/key checks may one checked atomic
Keychain update activate credentials and consume the request. Activation stays
disabled if any mandatory verification dependency is unavailable.

Transport and storage

Only authenticated paired house_arrest VendContainer for the exact selected
installed Mirsa main bundle. Validate response errors before AFC. Require exact
installed signed team/application/main-and-extension identity; Info.plist,
container possession and get-task-allow alone are not attestation. Unsupported
or unavailable identity validation or VendContainer fails, no VendDocuments or
legacy route. A holder of equivalent trusted pairing/container administration
remains inside the threat boundary; fingerprint comparison is still mandatory.

Root is Library/Application Support/MirsaNativeRefresh/v3 in private app storage,
directory 0700, files 0600, complete file protection, excluded from backup.
Producer never creates request directory or invents consumer markers.
Names are request.json, inbox.tmp, inbox.json, inbox.claimed. No Documents,
plaintext secret staging, URLs, clipboard, network listener or session export.
All path operations are root-relative and reject symlinks/nonregular files,
hardlinks, unexpected owner and traversal; enforce bounds with fstat and bounded
reads, not only pre-read metadata. Require nlink==1 for files.

One outstanding transaction and at most one encrypted response. Public request
at most4096 bytes, encrypted envelope at most524288 bytes, decoded plaintext
at most262144 bytes, ciphertext at most262144 decoded bytes. Inbox.tmp counts
toward the one-response quota. Producer writes bounded ciphertext only, closes
then atomically publishes without replacing an existing response. Re-read exact
unchanged request and installed identity immediately before publication.
After crash a bounded orphan cleanup may DELETE temporary encrypted data, never
promote it. Lock/expiry/failed protection setup means do not parse secrets.

JSON and primitive encoding

All objects below have exactly the listed keys unless explicitly optional.
Reject duplicates before dictionary materialization, unknown/missing keys,
invalid UTF8, trailing JSON, excessive depth, wrong scalar types and bounds.
Times are nonnegative UTC Unix integer seconds, not bool/float/exponent or
alternate numeric forms; canonical decimal has no leading zero except zero.
v is integer3. Hex is lowercase. Binary fields are RFC4648 padded standard
Base64 with exact decode/re-encode equality; no URL-safe alphabet or whitespace.
Bundle IDs are1..255 ASCII bytes [A-Za-z0-9.-], no empty dot components.
Team IDs are1..32 ASCII alphanumeric bytes. Pairing identifiers are1..128 ASCII
bytes [A-Za-z0-9-]. apple_account is1..320 UTF8 bytes, no control characters;
preserve exact spelling, never infer an account alias.

Explicit request

request.json has exactly v, request_id, created_at, expires_at, bundle_id,
team_id, recipient_public_key. It contains NO expected own-device hash.
request_id is32 CSPRNG bytes as64hex. recipient_public_key is raw32byte X25519
public key. Corresponding ephemeral private key lives only in the pending
Keychain state. Request bundle/team come from checked running signed identity,
not arbitrary plist. Need checked identity capability before emitting a request.
expires_at=created_at+600. Reject created_at>now+30 or now>=expires_at at every
read, comparison approval, peer verification and immediately before commit.
In-process monotonic deadline also bounds lifetime to600seconds, so wall-clock
rollback cannot extend it. A process restart invalidates pending request and
requires explicit new receiving action, including new key and request ID.

Strict sender device proof

Before writing a response, producer must get nonempty UniqueDeviceID from live
RSD INSIDE the pinned peer-authenticated tunnel, equal byte-for-byte to saved
record.peer.udid. No absent-value allowance, cached metadata fallback, IDFV or
normalization. peer.udid is the saved authenticated RemotePairing device UDID;
peer.identifier is its distinct cryptographic pairing identifier, not an alias.
If saved remotepairing_udid and live RSD UniqueDeviceID differ, fail; do not
manufacture a conversion. This equality is required even before first transfer.
device_id_sha256 is SHA256(exact UTF8 live UniqueDeviceID), lowercase64hex.
Native will independently repeat this check only after human approval.

Envelope and exact cryptographic bytes

inbox.json has exactly v, request_id, sender_public_key, device_id_sha256,
nonce, ciphertext, tag. Sender public key is32 raw X25519 bytes, nonce12 bytes,
tag16 bytes. Producer chooses fresh CSPRNG ephemeral sender key and nonce for
each response, never reuses private material after failure.

AAD is the concatenation of the following UTF8 values IN THIS ORDER, every
value followed by exactly one LF byte, including the final value.
MirsaNativeRefresh/v3
request_id
canonical decimal created_at
canonical decimal expires_at
bundle_id
team_id
recipient_public_key
sender_public_key
device_id_sha256

No value may contain CR, LF or NUL. Public-key fields in AAD use canonical padded
Base64 as transmitted, hash/ID use canonical hex. Recipient reconstructs request
fields ONLY from Keychain pending state, never from sender substitute values.
Salt is decoded32byte request_id.
Shared secret is X25519(sender private, recipient public), reject allzero/loworder.
HKDF-SHA256 output32bytes, info UTF8 "MirsaNativeRefresh/v3/key" + one NUL byte
+ raw SHA256(AAD).
AES256-GCM seals plaintext with that key, nonce and AAD. Use established
CryptoKit/Python crypto implementations, not handwritten cryptographic math.
Envelope v/request ID must exactly match pending state.
After decrypt and strict typed parse, require plaintext.request_id == protected
pending.request_id == envelope.request_id BEFORE fingerprint display or verifier
construction. Any mismatch rejects, preserves active state and permits no
activation. This is a required independent mutation fixture, not merely an
AEAD authenticity inference.

Typed plaintext

Plaintext has exactly v, request_id, apple_account, developer_team,
certificate_der, private_key_pkcs8_der, pairing_kind, pairing_record.
developer_team must equal request signed team. certificate_der and
private_key_pkcs8_der are canonical Base64, each decoded at most16384bytes.
Certificate is strict DER X509, key strict unencrypted RSA2048 PKCS8 DER,
no trailing bytes, other encoding/type, encrypted key or ambiguous parameters.
Validate key/public certificate match, validity/development usage and trusted
authorization for actual signed main/extensions/groups. Unsupported signer or
identity verification rejects. No CSR/revoke to make it fit.

pairing_kind is exactly "mirsa-rp-ed25519-v1".
pairing_record has exactly host_private_key_seed, host_public_key,
host_identifier, host_alt_irk, peer_udid, peer_identifier, peer_public_key,
and optionally peer_alt_irk. No names/models/plist blob. Seed/public keys32bytes,
host_alt_irk16bytes. Derive Ed25519 host public from seed and require equality.
Peer public must be valid, nonweak and different from host public.
Optional peer_alt_irk when present is16bytes, otherwise OMITTED, never empty/null.
Both sides reject invalid producer optional IRK, do not silently discard it.
The strict legacy-input policy below rejects even persisted empty peer_alt_irk.
All binary fields canonical Base64. Identifiers obey grammar above.

Mapping into strict native memory-only adapter is
host_private_key_seed to private_key,
host_public_key to public_key,
host_identifier to identifier,
host_alt_irk to alt_irk,
peer_udid/peer_identifier/peer_public_key/peer_alt_irk to same names.
No legacy parser, auto-pair, file loader, secret Debug or conversion that loses
peer pinning. SHA256(UTF8 pairing_record.peer_udid) must equal envelope device hash.
Structural record validation is not approval or producer authentication.

Session/token/password/cookie/adsid/serverURL fields are forbidden, not ignored.
Native uses only existing checked native Apple authentication later, or explicit
foreground sign-in/2FA when needed. Handoff itself performs no Apple auth.

Independent complete transcript confirmation

frame(x) is unsigned64bit bigendian byte length followed by x.
digest=SHA256(UTF8 "MirsaNativeRefresh/v3/approval" + NUL +
frame(AAD)+frame(nonce)+frame(ciphertext)+frame(tag)).
Lengths count decoded bytes, not Base64 text except textual fields inside AAD.
Both apps compute digest independently from their own actual transfer bytes.
Display ALL64 lowercase hex characters as16groups of4; no truncation, QR-only,
sender-supplied digest, public-key-only comparison or boolean comparison token.
Mirsa computes only after successful AEAD and typed validation and shows exact
app/team and expected-device hash context. aShell displays its own digest locally.
The two displays stay available for comparison without copying secrets.
No fingerprint is exported to clipboard/URL/log as an approval mechanism.

Mirsa requires active foreground scene, exact displayed digest/request binding,
unexpired transaction and explicit «هاد جهازي» tap. Present text clearly requiring
comparison with aShell's complete independent display. Going inactive,
backgrounding, rotating request, changing bytes/identity, expiry or any failure
clears in-memory approval. AppIntent/background cannot approve or import.
Return from background requires revalidation and a fresh tap. A first successful
import needs one tap; any replacement transfer needs a fresh full ceremony.

Postapproval one-shot verification

Only the approved in-memory record may create a restricted, nonexportable,
single-use verification attempt. It must pin peer key/identifier and authenticate
fresh handshake, then get nonempty live RSD UniqueDeviceID equal record.peer_udid
AND hash equal approved device_id_sha256. No fallback or generic capability
escapes this scope. Always close verification transport before state commit.
Failure/timeout/cancellation/foreground loss clears approval and pending state.
This is verification of the human-selected paired peer, NOT an independent
native read of the physical phone executing Mirsa.

Atomic native state and crash behavior

One narrow private Keychain generic-password item, exact fixed service/account,
existing intended private access group, accessibleWhenUnlockedThisDeviceOnly,
synchronizable false. All SecItem statuses checked. Single actor serializes all
UI/import/intent access; no extension/background actor may import.
Whole item is schema_version3, active optional CredentialBundleV3,
last_consumed_request_id optional64hex, pending optional PendingV3.
CredentialBundleV3 contains typed checked plaintext plus approved device hash,
approved transcript digest, approved signed main/extensions identity snapshot
and activated_at; it excludes recipient private key and session tokens.
PendingV3 contains exact request fields plus recipient private raw32byte key
and pending_process_nonce32bytes. Approval is NEVER stored as true durably.
In-memory actor tracks process_nonce and deadline. A new process invalidates any
pending state preserving active/last_consumed, and deletes orphan ciphertext.
No automatic promotion or reconnect on restart.

Idle(active?,consumed?) becomes Pending only via explicit foreground receive and
checked whole-item update. Failure leaves old state intact. Request file is
published only after pending persistence succeeds; missing file after crash
does not authorize regeneration without fresh action.
Pending becomes Quarantined with ciphertext ONLY, no active-state update.
A valid comparison view and tap produce Approved in memory only.
Approved becomes Verified in memory only via the scoped peer check.
One checked SecItemUpdate then atomically replaces active with validated new
bundle, sets last_consumed_request_id, and clears pending including private key.
That update is the single activation linearization point. Recheck actor
generation, exact transcript, foreground and both deadlines immediately before.
Never delete old item then add new one. Never split credentials and consumed
journal across items. A failed update is NOT success; re-read checked state before
any further action. If outcome cannot be established, block and require fresh
foreground recovery, no retry activation. Existing active credentials survive.
After confirmed commit remove encrypted inbox/claimed/tmp/request; cleanup failure
is harmless to authority. After a postcommit crash, consumed ID prevents reapply.
A precommit crash never creates active credentials and invalidates pending.
Only nonsecret fixed failure classes may be logged, never decoded data/errors
that interpolate secret material. Key bytes should be cleared where APIs permit.

Producer work requested after this draft passes review

Producer owner1b0d454b only, coordinated through parent. aShell fallback refresh
remains PARKED. Implement separate explicit handoff preparation/sending command,
not install/refresh side effect. Enforce strict live RSD identity check, typed
schema/key/cert validation, exact installed consumer identity, private container
error checks, bounded request parsing and unchanged-request publication,
exact v3 AAD/HKDF/AEAD/framed fingerprint plus full local display.
No native changes by producer, no packaging/run/grant until parent approval.
Return concrete signed identity/VendContainer capability gaps; do not substitute
metadata or request defaults. Existing aShell successful installer stays unchanged.

Required offline producer/consumer evidence before enabling

Freeze synthetic fixtures using deterministic test-only sender/recipient keys,
requestID,nonce, valid typed test payload and time. Check exact AAD bytes,
shared secret, HKDF info/key, plaintext bytes, ciphertext, tag and full digest in
Python and Swift independently. No real Apple/pairing secrets in fixtures.
Use positive crypto/structural fixtures separately from real Apple trust tests;
a synthetic certificate never grants production credential authority.

Required mutations include every AAD field, nonce/ciphertext/tag, allzero X25519,
duplicate/unknown keys at every level, noncanonical integers/base64/hex,
invalid UTF8/size/depth, weak peer/host mismatch, missing/wrong live RSD identity,
foreign peer, exact request/key/identity substitution, mismatched independent
display and foreground-loss at each phase. Cover expiry at display/tap/verify/
commit, wall-clock rollback, monotonic timeout, concurrent UI/intent requests,
symlink/hardlink/quota/races, all Keychain OSStatus outcomes and crash before/
after every durable operation. Assert old active state survives every rejection,
no replay reconnect/reapply, no secrets in logs/files/URLs/clipboard, no auth/
sign/install from pending/verification, no legacy or unavailable-channel fallback.
All native activation remains disabled until security review, executable offline
cross-language tests, checked signed-identity capabilities and compile CI succeed.

Review corrections (reviewer 528521bb, applied to this draft)

This document replaces v2 explicitly; no v2/v3 mixing. Version value is integer3
in request, envelope and plaintext. The three frozen strings are
MirsaNativeRefresh/v3 (AAD first line), MirsaNativeRefresh/v3/key (HKDF info
prefix) and MirsaNativeRefresh/v3/approval (fingerprint prefix). Any other
version or domain string is rejected, and cross-version fixtures must fail.

Identifier grammar correction: pairing identifiers AND peer_udid are1..128 bytes
of ASCII letters, digits and hyphen only, exactly as the current native pinned
parser. This replaces any earlier wording about arbitrary noncontrol ASCII on
both sides. peer_alt_irk is omitted or exactly16 decoded bytes; null, empty
encoded value, other lengths and unknown fields reject. Weak peer key,
host key equal peer key and host seed/public mismatch also reject.

AAD source: native takes request fields from protected pending state, and
sender_public_key plus device_id_sha256 from the initially untrusted envelope.
Successful AEAD authenticates them but grants no device authority. Before the
fingerprint is displayed native requires SHA256(UTF8 plaintext pairing_record.peer_udid)
equal envelope device_id_sha256. After the tap the live nonempty authenticated
RSD UniqueDeviceID must equal that peer_udid and reproduce that hash. No
metadata or missing-value fallback.

Restricted verifier: the existing generic tunnel connect capability must never
reach pending/import code. A private one-shot verifier consumes the approved
transaction, performs ONLY pinned peer verification and live identity read,
drops all transport, and returns a result bound to the exact request, transcript
and state generation. No service client, socket, tunnel or session survives.

Approval binding: volatile approval is bound to immutable request, complete
transcript and monotonically increasing state generation. After EVERY await and
immediately before commit recheck generation, request, transcript, both expiry
deadlines, foreground and unlocked state. Actor isolation alone is insufficient
against reentrant rotation. Cancellation, replacement input, backgrounding,
locking or restart invalidates approval and prevents late completion from
committing. Active credentials survive every rejection, timeout or Keychain failure.

UI text must state that «هاد جهازي» attests the intended device and matching full
transcript, not cryptographic proof of physical co-location. Signed
main/extension identity and certificate authorization gates stay unresolved
until implemented and tested; CandidateArtifact stays noninstallable.

Additional required vectors: device-hash substitution, payload/live-peer mismatch,
all v2/v3 mixing cases, malformed optional IRK, request rotation during
verification, lock/background cancellation, restart and commit failure.


Producer residual review resolution, superseding fd912323

This is still a frozen review candidate, not implementation clearance.
Conditional availability of cryptographic primitives is not capability or
end-to-end clearance. Producer sender and native feature remain disabled.
No source/runtime/device/auth changes accompany this contract amendment.

Raw legacy record inspection is mandatory BEFORE HostIdentity.from_dict,
from_bytes or any other permissive conversion/coercion. Read the original
private plist with a strict size bound, duplicate and type checks, inspect raw
values, and reject malformed input. Do not generate missing host_alt_irk, use
random defaults, coerce strings/data, auto-repair, re-pair or regenerate keys.
A valid strict raw record may then be mapped into the typed v3 representation.

Explicit conservative optional-IRK decision: if peer_alt_irk is absent in the
raw original plist, OMIT it from v3. If present it must be raw data of exactly
16bytes. Persisted empty data b'' REJECTS with incompatibility, rather than being
treated as proven absence. The legacy path may have collapsed malformed and
absent values to b''; neither this contract nor a later conversion can recover
that provenance. Other malformed present values reject without repair.
This strict choice may exclude otherwise functioning legacy records. Do not
silently relax it for compatibility. Native v3 still accepts omission or16bytes
only; never null or empty Base64.

Live identity evidence is specifically the properties result from the SAME
pinned peer-authenticated Session being used for this handoff. Before request
use and before response publication require Session.properties['UniqueDeviceID']
to exist, be a nonempty string and equal raw validated record.peer.udid exactly.
Derive hash from that live value, never from saved peer_udid alone.
Session.udid and TransportSnapshot are NOT identity evidence: existing paths
can substitute saved metadata when live identity is missing. Missing, wrong
type, empty or mismatching live properties block handoff, without fallback.

Capability ownership and currently unresolved transport

The file ownership/nlink/fstat/no-follow/protection/backup checks above are
consumer-local requirements enforced through native protected-container APIs.
They are NOT assertions that AFC can perform those local operations.
Producer has separate requirements: authenticated exact VendContainer selection,
strict response validation, root-confined safe paths, request bounds and stable
identity, encrypted-only bounded writes, quota, exclusive no-replace atomic
publication, and evidence that the selected destination has the required
protection/backup policy. Consumer-local checks cannot be impersonated by a
producer-written marker or treated as proof of producer-side atomicity.

Current Python transport has NO implemented HouseArrest VendContainer client.
Current AFC exposes no established fstat/owner/nlink/no-follow/protection/backup
verification or exclusive atomic no-replace publication capability.
None of those properties is waived or deemed satisfied by ordinary rename,
path metadata, container possession or successful read/write. Every retained
producer property needs concrete documented platform capability and executable
offline tests plus later separately authorized compatibility evidence.
Until a reviewed channel establishes ALL required producer properties, transfer
remains unavailable. Do not substitute VendDocuments or plaintext staging.
Consumer-local enforcement alone does not clear producer-channel requirements.

Every strict bounded read obtains at most limit+1 bytes, rejects overflow and
proves end of input at or below the bound. Returning exactly limit bytes from
a helper that might truncate is NOT proof of a bounded complete object.
Enforce this for raw private plist, request, envelope and other bounded inputs.
Parsers must separately reject duplicate keys and trailing/malformed material.

Signed installed identity remains an explicit unsatisfied authorization gate.
No accepted cryptographic installed-main/extensions/groups authority is
established by this draft. A future evidence-source proposal must bind actual
installed executable signature/entitlements to main and complete extension
inventory, developer team, application identifiers and authorized groups, with
trust chain and signer checks independently reviewed. Lookup metadata,
request-declared bundle/team, snapshot plist, get-task-allow or VendContainer
possession cannot supply that authority. Both peers remain blocked on this gate.
The parked Python CMS route is NOT revived or accepted; encryption compatibility
with old cryptography does not establish certificate/profile-chain validity.
Native exact signer/output-verification gates remain independently unresolved.

Primitive implementation and validation capability

If separately authorized later, Python must use maintained cryptography APIs,
specifically cryptography.hazmat.primitives.kdf.hkdf.HKDF with hashes.SHA256,
not handwritten device_transport.crypto.hkdf. cryptography3.4.8 supplies the
X25519, Ed25519 derive/verify, AESGCM and HKDF/SHA256 primitives needed for
conditional framing feasibility; that is not trust-validation clearance.
Python AESGCM produces ciphertext||tag; split the final16bytes as tag and
rejoin identically for decryption. No alternative tag representation.
Valid nonweak Ed25519 peer-point policy requires an established maintained
validation capability and negative fixtures. Ed25519PublicKey.from_public_bytes
length acceptance alone is NOT clearance. If equivalent strict point validation
cannot be established on either peer, handoff stays disabled; no weak downgrade
and no custom point math.

Fixture exactness and display bytes

Freeze literal plaintext UTF8 bytes, not only a parsed JSON object or serializer
settings. Production authenticates actual plaintext bytes; never normalize
ciphertext to compare equivalent JSON. Independent Python and Swift tests must
match frozen expected AAD, shared secret, HKDF info, derived key, ciphertext,
tag and full digest separately. A shared generator or successful roundtrip is
insufficient; no fixture execution or implementation is claimed by this draft.
Comparison display is exactly16groups of4 lowercase hex characters separated
by ONE ASCII space, no leading/trailing space. Grouping is display only.
Hashing uses the raw domain/frame bytes specified above, never formatted text.

Outstanding blocking register

Producer raw strict importer/checks are not implemented. Exact live properties
check is not established in the sender. Private channel and exclusive bounded
publication protections are not established. Cryptographic installed identity
authority and nonweak-point validation are not established. Independent literal
Python/Swift vectors are not executed. Native consumer, signer and output gates
are not cleared. Therefore source secret-transfer implementation is on HOLD,
feature remains NOT_CONFIGURED, and this document grants no device/run/auth/
CSR/revocation/CI/merge/publish permission.


Smallest next feasible offline work, not a claim that blockers are solved

The conservative legacy empty-IRK rejection above is a final explicit policy
choice for this candidate, not a recovered absence claim.

Only offline literal-vector work and capability research are currently feasible.
Keep three blockers distinct from that work: private-channel guarantees,
installed signed identity/cert authorization, and native interoperability.
None is solved by this appendix or by architectural conditional clearance.

Smallest private-channel candidate remains authenticated HouseArrest
VendContainer, with a new minimal scoped client rather than a general file
transfer facility. That is only a candidate: existing AFC primitives do not
satisfy retained protections. Before any secret-transfer implementation, a
read-only capability evidence proposal must identify actual supported protocol
operations for request complete reads and exclusive atomic publication, and how
producer verifies consumer-owned protected destination policy. If those cannot
be established, this channel is rejected; changing them needs an explicitly
reviewed contract revision, not an implementation shortcut. No smaller safe
channel is currently established.

Smallest signed-identity candidate is a native-produced platform-verified
running-code main/complete-extension entitlement snapshot cryptographically
bound into the request and full approved transcript, with a separately reviewed
authority binding it to the installed recipient. It is NOT accepted as evidence
yet: self-declared native bytes, possession of recipient key, or the same
untrusted container cannot bootstrap that binding. Need a concrete platform
code-signature/trust evidence source and verification route first. Until that
exists the sender cannot claim exact installed code identity. This draft does
not name an invented supported API or claim that human comparison verifies
code signature authorization.

Certificate authorization is separately blocked. A concrete accepted source
would have to validate the actual developer signer and Apple-authorized team/
profile entitlements against that verified installed identity, with valid
certificate/private-key match and chain/usage/time checks. No such producer
authority is approved here. The parked CMS implementation stays parked.

Thus the smallest feasible next deliverable is synthetic independent
cross-language literal crypto/schema fixtures, with positive crypto cases
explicitly NOT positive Apple trust or transfer authorization, plus a read-only
capability evidence table. It is not an executable sender or a staged secret
transfer. If evidence remains unavailable, remain disabled and report precisely
which requirement cannot be met instead of producing more nominally resolved
drafts.

Security reviewer a5524e63 grants architectural conditional clearance only
after the three-way request-ID equality above. Add mutation tests changing only
plaintext.request_id while AEAD remains valid; reject before display/verifier.
No secret-transfer implementation or enablement clearance follows.
