Automatic handoff v4 exact binding addendum

This addendum is normative and supersedes ambiguous digest, plist, time and
account wording in NATIVE_AUTOMATIC_HANDOFF_V4.md. Review candidate only.
Do not encode sender bytes until both documents are reviewed together.

F(x1,...,xn) means the same u32 big-endian length plus exact bytes for every
field as the v4 contract. No implicit separators. U(n) is exactly u64 big endian.
H is SHA256. Domain strings below are exact ASCII without trailing NUL.
Digest lengths are 32 raw bytes. A vector is F(U(count), entry1,...,entryN).

Target identity digest

H(F("MirsaNativeRefresh/v4/target-identity", U(4),
authorityPolicyDigest, mainBundleID, teamID, applicationIdentifier,
certificateDERDigest, completeCodeInventory, completeGroupInventory))

authorityPolicyDigest is H of exact independently trusted verifier-policy bytes,
provisioned outside the incoming envelope. Those policy bytes specify accepted
Apple trust anchors, signer-chain validation, identity and entitlement constraints.
It is not a remote policy label. certificateDERDigest is H of exact leaf
certificate DER, after canonical DER and trusted authorization verification.

completeCodeInventory is the vector of ALL signed code objects, including main,
extensions, frameworks and signed executable bundles, never only extensions.
Each entry is F(relativePath, kind, bundleID, executableRelativePath,
applicationIdentifier, teamID, codeDirectoryAlgorithm, codeDirectoryDigest,
entitlementsDERDigest, certificateDERDigest).
kind is exactly main, extension, framework or executable. Main relativePath is
".". Other paths are relative ASCII path components of alphanumerics dot
underscore hyphen, separated by "/", no empty/dot/dotdot component. executable
paths obey the same grammar without "." exception. Bundle/team/application IDs
use the v3 restricted identifier grammar. Framework IDs may be absent ONLY as
empty fields if independently verified not to have the corresponding signed
entitlement; absence is distinct from an invented value. main and extension
entries require nonempty authorized values. codeDirectoryAlgorithm is exactly
"sha256" and its digest is the FULL 32-byte SHA256 digest, not truncated cdhash.
Unsupported signature algorithms are NOT_CONFIGURED, not normalized.
entitlementsDERDigest is H of exact canonical DER entitlements validated against
the independently trusted policy. Entitlement absence requires verifier-attested
empty field, not arbitrary empty dictionary. Certificate may differ by object
only if explicitly authorized by the trusted policy. Inventory must be complete,
with every signed object cryptographically verified and no unexpected objects.
Sort entries ascending by raw relativePath ASCII bytes. Duplicate paths,
duplicate main, missing main or ambiguous executable inventory reject.

completeGroupInventory is a vector with exactly one entry for EACH code inventory
path in the SAME sorted order, even when group arrays are empty. Each entry is
F(relativePath, keychainGroupsVector, applicationGroupsVector).
Group vectors are F(U(count), group1,...groupN), sorted by raw ASCII bytes.
Groups use nonempty ASCII alphanumerics dot hyphen, max255 bytes. Duplicates
reject, they are NOT deduplicated. Authorize exact group values from signed
entitlements against the same independent policy. These vectors are redundant
with entitlement hashes intentionally, to prevent incomplete group projection.
Maximum signed objects 128, groups per kind per object 128, manifest 131072 bytes.
Apply bounds before any allocation. The digest never confers identity itself.

Producer authority digest

H(F("MirsaNativeRefresh/v4/producer-authority", U(4),
trustedPairingPolicyDigest, hostEd25519PublicKey, hostIdentifier,
peerEd25519PublicKey, peerIdentifier, peerUDID))

trustedPairingPolicyDigest is H of exact locally trusted existing-pairing
selection policy bytes, not imported data. Keys are validated raw32 Ed25519
public points; identifiers and UDID are 1..128 ASCII alphanumerics or hyphen.
Host public key must derive from the already trusted local host seed.
The peer key/identifier/UDID come from the already trusted pairing BEFORE this
transaction and match the same pinned authenticated live session. This digest
includes no private seed or IRK. It is not an a-Shell executable attestation.
The consumer obtains the expected authority through the authorized protected
container bootstrap capability, NEVER from the imported peer alone. The
independent-provenance gate remains unavailable until actual implementation
and security review establish it. Repeated producer or target digests must be
exactly equal to that capability's expected values.

Original raw pairing plist

V4 accepts ONLY a UTF8 XML 1.0 plist dictionary, at most65536 bytes. No binary
plist, nested containers, integers, floats, booleans, dates, UID or null.
Allow standard XML declaration and the exact Apple plist 1.0 DOCTYPE emitted by
plistlib, without fetching the DTD. No internal subsets, custom entity declarations,
external expansion, comments or processing instructions. Ordinary XML escapes
for string text are allowed. Exactly one plist version1.0 root containing one
flat dict. Only trailing XML whitespace is permitted after the closed root;
reject trailing second roots, bytes or data. Require full stream consumption.
A bounded event parser must reject duplicate keys, unknown keys and wrong scalar
types BEFORE constructing a dictionary or invoking HostIdentity/defaults.
No string/byte coercion, random defaults, missing-value repair or normalization.

Required keys and exact scalar types are
public_key data32, private_key data32 Ed25519 seed, identifier string,
alt_irk data16, peer_public_key data32, peer_identifier string, peer_udid string.
identifier, peer_identifier and peer_udid are nonempty <=128-byte ASCII
alphanumerics or hyphen. peer_udid equals the authenticated live peer ID.
Optional keys are peer_alt_irk data16, peer_name string and peer_model string.
Those two optional strings are exact UTF8 <=256 bytes without control characters.
No other keys. XML data uses standard Base64, whitespace permitted only in data
text as XML plist wrapping, decoded values have the exact lengths above.
Require canonical RFC4648 decode/reencode after stripping XML ASCII whitespace;
reject bad padding or nonalphabet bytes.
The host public key must equal that derived from the seed. Validate both points
using audited maintained Ed25519 primitives, reject weak/small-order/noncanonical
points and a peer key equal to the host. The host alt_irk is always present.
Optional peer_alt_irk may be omitted ONLY if the ORIGINAL raw source lacked it.
A present empty/malformed raw peer_alt_irk MUST reject, never omit to repair.
If the source contains empty peer_alt_irk, this route is unsupported until a
separately approved compatibility change. Producer MUST validate original raw
bytes before conversion; validated presence metadata must survive conversion.
Native validates received raw bytes independently. No session or lockdown
extras, and no lossy import through the legacy decoder.

Clock, identifiers, account and complete reads

UTC times are unsigned Unix seconds in exact8byte U encoding. Enforce
created < expires <= created+600 with checked arithmetic, no overflow.
At each boundary require created <= now+30 using checked/saturating addition,
and now < expires. Monotonic deadline is established when pending is created,
never extended by remote values or wall rollback. Process restart invalidates
pending, rather than recreating a deadline from wall time.
Device and pairing identifiers are restricted ASCII as above.
Account is NOT an ASCII identifier. It is exact nonempty valid UTF8, at most320
BYTES, no Unicode control characters, no casefold/normalization/alias inference.
The same exact account bytes are covered by AEAD. Its syntax is not proof of
account ownership or signing authority.

Every file read is bounded with limit+1 and EOF proof, not metadata size and
not a single read(limit) that could silently truncate. Short reads are not EOF
unless the underlying authenticated stream explicitly indicates EOF. Reject
overflow, changing file identity/size or absent stable-handle guarantees.
Native exact handle identity and producer AFC capabilities must be independently
evidenced. A mock asserting them does not establish a platform guarantee.
Canonical framed wire parsers reject trailing fields and premature EOF.
