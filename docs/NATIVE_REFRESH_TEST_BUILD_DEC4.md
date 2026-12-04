Native self-renewal compile-only checkpoint

This branch is a test-build scaffold, not a functional renewal delivery. It must
not be used for a device run. No native credentials are active. No producer
interoperability, physical-device test, Apple authentication, merge or production
publication has occurred.

Implemented boundaries

MirsaNativeRefresh is the single new UI and shortcut entry. It always throws
NOT_CONFIGURED. isReady is immutable false. The settings button is disabled and
the foreground-only "جدّد مرسى" intent returns false with a localized explanation.
Neither entry calls ensureSession, installSelf, refreshAll, revocation or legacy
pairing. Existing unrelated update/install buttons have not been changed.

The isolated Rust exact-refresh candidate signer accepts typed pinned-tunnel
authority rather than a legacy pairing path or cached UDID. New profiles require
verified signer-bound CMS and exclusive Apple chain authorization. The candidate
policy preserves the full captured main/extension entitlement dictionary, exact
application/team IDs, keychain/application groups, unique explicit profiles,
strictly advanced per-bundle expiry, matching key/certificate, device coverage,
and certificate validity through every new expiry.

The signer rejects unsupported vendor-discovered executable bundles and
nonempty framework/dylib entitlements before modification instead of stripping
them. It compares every discovered MachO entitlement dictionary after a single
recursive root signing pass. This semantic comparison is NOT a cryptographic
code/resource-seal verifier.

Its result is deliberately CandidateArtifact with installation_allowed=false.
It is not wired to installation or exposed over FFI. Missing mandatory proofs
are a trusted immutable running/installed baseline, cryptographic verification
of every output CodeDirectory/CMS/DER entitlement/resource seal, and approved
native handoff credentials. These are enforcement work, not boolean switches.
No real profiles or successful trusted-signature fixtures are present.

Concrete handoff dependency

Cryptographic peer identity is not proof of physical co-location. The pinned
pairing path can establish a particular authenticated peer plus a live RSD
UniqueDeviceID. A profile's ProvisionedDevices list is an authorization allowlist,
not a read of the current phone, even if it contains one entry. Native currently
has no approved independent own-UDID read without legacy pairing. Do not use
IDFV, a cached/metadata UDID, a private API or an unproved alias for this purpose.

Existing proposed v2 requires that independent own-device hash before the final
request. That ordering remains frozen, not silently weakened. Native activation
must remain unavailable.

Bounded UNTRUSTED encrypted pending material may be quarantined before proving
intended-device binding. This grants no authority. Required behavior is private
protected non-symlink storage, one transaction, explicit bounded size/quota,
short expiry and deletion on invalidation. Pending ciphertext, successful AEAD,
a parsed record, a received UDID or a restart must never activate credentials,
open an authorized device session, sign/install, overwrite active state or
auto-promote a transaction. No quarantine implementation is claimed here.

Minimal owner decision for a separate reviewed v3 contract

Approve or reject replacing the prerequisite independent native physical-UDID
read with an explicit user attestation of the intended phone, checked against
the already-working aShell authenticated-device display.

If approved, v3 must require aShell to obtain a nonempty UniqueDeviceID inside
its authenticated live tunnel and exactly match the saved pairing peer. Missing
RSD identity must fail, never fall back to the record. The exact semantics of
remotepairing_udid versus classic UniqueDeviceID must be frozen before code.

A preliminary untrusted public device proposal may then precede a fresh final
device-bound request. Both apps independently display the COMPLETE final
transcript fingerprint, including identities, request/key material and complete
ciphertext/tag/nonce framing. The user compares both full displays and explicitly
attests in foreground that this is the intended same phone. Changing any byte
invalidates approval. A fingerprint supplied by the sender is insufficient.

Before activation, require strict AEAD and typed payload validation, exact signed
running-app/team/extension identity binding, matching private key/certificate,
pinned peer proof, and a nonempty authenticated RSD UDID equal to the
sender-confirmed expected identity. No self-declared UDID is trusted.
Only after every check and explicit foreground confirmation may ONE atomic
unlocked-device-only Keychain update consume the request and activate credentials.
Expiry/replay/crash failures preserve prior active state and never auto-activate.
No plaintext secret file, legacy conversion, silent import or fallback is allowed.

This explicitly changes the trust model to human-attested intended-device
binding. It does not claim a native cryptographic proof that both apps occupy
the same physical phone. Pending ciphertext may be designed/tested without that
decision, but native credential activation may not be enabled.

Validation

Rust policy unit tests and source guard tests are offline only. Source guards
do not validate runtime Swift behavior, iOS compilation, producer AEAD
interoperability, genuine Apple CMS acceptance or a device installation.
Parent owns macOS compile/test-build CI dispatch after the branch is pushed.
