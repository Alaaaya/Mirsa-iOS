# Native pinned transport review checkpoint

Implementation commit: `97b7156b139a8de777441357b8a138473e2b5c6b`.

This is a compiled Rust component, NOT a working app feature, artifact, physical-device verification, or production mitigation claim. No Swift, FFI caller, tunnel consumer, native import, App Intent, native session, or exact signing pipeline is wired to it yet. No device, account, signing, install, revoke, pairing, CI, merge or publish was performed.

## Reproduce component tests

From repository root on Linux with Rust and network-resolved dependencies:

```sh
cargo test --manifest-path rust-core/vendor/idevice/Cargo.toml --no-default-features --features remote_pairing,ring,tcp --lib remote_pairing::
```

Actual result: **23 passed, 0 failed**, 9 unrelated tests filtered. Two existing warnings (unused RsdProvider, deprecated rustls ring default provider). Compile includes the actual production modules, not a substituted implementation. Standalone vendor Cargo.lock resolution churn was restored, not committed. iOS target, Swift and app integration compilation remain pending. Build output was deleted after verification to maintain the host disk cap. No fixture uses real credentials.

## Files and boundaries

`rust-core/vendor/idevice/src/remote_pairing/pinned_record.rs` defines a new non-Debug, non-Serialize record. It has no legacy conversion or filesystem API. A bounded flat plist decoder rejects unknown/duplicate/nested fields, unknown session fields, missing pinned peer fields, host seed/public mismatch, weak/reflected peer key, malformed field types and key lengths. IDs deliberately require ASCII alphanumeric/hyphen, 1..128 bytes. This is a restricted producer contract, not a promise to import every historical peer ID. Record validity is structural, NOT authorization or provenance. `matches_authenticated_udid` must be called against real UniqueDeviceID from the authenticated tunnel by a future consumer before credentials/signing. No caller may use cached metadata, mDNS or vendorIdentifier instead.

`pinned_connection.rs` defines a separate `PinnedRemoteSession`. No Deref, unverified constructor, record conversion, PIN callback, pair-setup, legacy validation or legacy fallback is exposed. `connect_signing` is the actual production path used by `connect`, with a private signer boundary used by same-module tests. Each attempt generates a fresh X25519 secret. M2 must authenticate against the pinned peer before that boundary. Host M3 is signed/encrypted only after authentication. M4 must equal the exact state-4 acknowledgement. Only then are per-message ciphers and TLS-PSK promoted. Raw X25519 is used as PSK and derives existing ClientEncrypt-main/ServerEncrypt-main ciphers, never the M2/M3 verification key. Deadlines/cancellation and secret erasure require further integration work; callers must not ship this checkpoint as complete.

`verified_peer.rs` is unchanged from audited SHA256 `4ae5f863bad2470dbf30c4cc30b6ae2a7aed92d9069c872782ba07577e9086ac`. It rejects noncontributory/reflected exchange, malformed exact TLV fields, invalid AEAD, wrong pinned ID and invalid strict Ed25519 proof. Fragmented/extra/repeated fields currently reject, a deliberate restricted fail-closed interoperability boundary still needing physical confirmation.

The earlier compiled commit `5172e07e082e49351f735af52b97c1da34aed115` removes the decoded pairing dictionary secret log globally. **Unrelated legacy connect/validate still does not authenticate the device proof and still has its historical fallback behavior.** No blanket legacy security fix is claimed.

## Synthetic fixtures and actual signer-negative integration

Fixtures are embedded under `#[cfg(test)]` in those three production files. `pinned_connection::tests` implements the actual RpPairingSocketProvider. It checks the actual sent host M3 Ed25519 signature, its encryption, and host/peer role order. Ten malformed peer scenarios pass through the same async production signing boundary and assert zero calls to that signer, exactly handshake+M1 writes, no M3 and no fallback. Scenarios include wrong saved peer key, wrong ID, bad tag, bad signature, reflected/low-order ephemeral, truncated/duplicate fields, reversed signature transcript and wrong nonce. Valid exchanges sign once, compare raw PSK with independent peer X25519, and ensure different host ephemeral keys across attempts. Invalid final M4 cannot return a session.

The original 6-test crypto-only audit snapshot remains at `/tmp/mirsa-peer-audit-frozen`, with copied immutable `src/verified_peer.rs`, `src/lib.rs`, Cargo.toml and Cargo.lock. Run `cargo test --manifest-path /tmp/mirsa-peer-audit-frozen/Cargo.toml --offline --locked`. It does NOT substitute for the 23 production component tests above. Reviewer independently confirmed those original six tests. Do not delete the referenced audit snapshot during review.

## Reference-only research and license boundary

Current SideStore HEAD inspected was `4f3d18d98c5fbee72c80f787ceb2e8e09ded60a6`. AGPL source is research only; no code copied. Exact references:

https://github.com/SideStore/SideStore/blob/4f3d18d98c5fbee72c80f787ceb2e8e09ded60a6/AltStore/Intents/App%20Intents/RefreshAllAppsIntent.swift

https://github.com/SideStore/SideStore/blob/4f3d18d98c5fbee72c80f787ceb2e8e09ded60a6/SideStore/Core/Operations/PipelineOperations/ResignAppOperation.swift

https://github.com/SideStore/SideStore/blob/4f3d18d98c5fbee72c80f787ceb2e8e09ded60a6/SideStore/Core/Pairing/PairingFileManager.swift

App Intent dispatches to the existing shared refresh manager; foreground constraints still apply. Generic re-sign mappings are not a safe exact-self-identity recipe. Their pairing-file persistence is not a solution to our no-plaintext-secret-file requirement. Sources were fetched into `/tmp/mirsa-sidestore-ref0.txt` through `ref5.txt`; exact paths above were verified against the pinned GitHub tree API.

Apple official HomeKitADK pinned revision `fb201f98f5fdc7fef6a455054f08b59cca5d1ec8`:

https://github.com/apple/HomeKitADK/blob/fb201f98f5fdc7fef6a455054f08b59cca5d1ec8/HAP/HAPPairingPairVerify.c

It defines device ephemeral || peer identifier || host ephemeral, HKDF-SHA512 Pair-Verify-Encrypt-Salt/Pair-Verify-Encrypt-Info, nonce four zero bytes + PV-Msg02 and empty AAD. The RPPairing reference https://jkcoxson.com/blog/rppairing-spec agrees on these M2 labels/nonces but describes peer verification as optional. Pymobiledevice3 has historically skipped M2 decryption. Consequently **actual iOS27 RPPairing device-proof compatibility remains physically unproven**, not independently established by the HAP reference alone. This implementation fails closed if proof is absent rather than downgrading.

## Remaining activation gates

Producer active device_transport/pairing/host.py acts as SRP SERVER and authenticates device M5 ControllerSign proof before saving peer after M6; different old client modules are not interchangeable provenance evidence. Native import must require authenticated approved-producer handoff, independently compared complete transcript on both devices, strict one-use transaction and no plaintext staging. Presence of peer fields alone never proves their origin. Protocol remains unfrozen pending end-to-end native capability.

Remaining work includes memory-only pinned tunnel/UDID consumer; checked ThisDeviceOnly Keychain transaction and CryptoKit AEAD handoff; identity-entitlement signed metadata verification for main and every extension; checked existing native auth/foreground 2FA; exact-preserving signer and per-bundle newer verified profiles bounded by certificate expiry; localizations; App Intent and UI; cross-language full cryptographic fixture; negative integration tests; compile-only parent-owned CI. No producer sender may be activated from this checkpoint.

## Cancellation-safe RPC revision

The typed session now owns `Option<SecretSessionClient>` and takes it BEFORE
awaiting any encrypted RPC. It restores ownership only after a fully authenticated,
parsed response. Send failure, receive failure, malformed AEAD, and dropping a
cancelled future permanently poison this session. Further requests and PSK access
fail without touching the socket. The guard zeroizes the raw PSK on drop; the
ChaCha20Poly1305 type separately zeroizes its keys on drop. Legacy RPC behavior
is intentionally unchanged.

The actual production wrapper's socket fixtures now exercise first-write send
failure, receive failure, malformed ciphertext, and cancellation while awaiting
the response. Each proves exactly one encrypted write total after a second,
different request is rejected. Successful sequential calls are independently
decrypted with the CLIENT role key at nonce 0 and nonce 1; mock replies use the
SERVER role key at those nonces and must decrypt successfully in production.
The narrow suite now passes 25 tests. This remains component-only: no native
self-refresh connection/Swift entry exists yet, and it is not readiness approval.

### Exact narrow audit dependency graph

`docs/NATIVE_PINNED_AUDIT.Cargo.lock` freezes the graph actually tested (SHA256
`7f2deac7bfdeac7742d829cf8ce716434c95d2e20abdd1c5128cf8b6a01edc0a`).
In an isolated checkout, copy it over `rust-core/vendor/idevice/Cargo.lock`, then:

```sh
cargo fetch --locked --manifest-path rust-core/vendor/idevice/Cargo.toml
cargo test --locked --manifest-path rust-core/vendor/idevice/Cargo.toml \
  --no-default-features --features remote_pairing,ring,tcp --lib remote_pairing::
```

The owner's standalone vendored lock is restored after testing; only the named
audit snapshot is versioned with this revision. No runtime secrets or real-device
fixtures are part of these tests. Remove only the isolated build target after
review to keep the host below its storage cap, not referenced frozen harnesses.

## Memory-only tunnel checkpoint

New `tunnel_create_pinned_memory_async` accepts ONLY a `PinnedPairingRecord`
and explicit RawPairing or RemoteXpc selection, not a filename, PIN callback or
legacy record. It has a total 45-second timeout. Its only pairing path is
`PinnedRemoteSession::connect`; there is no pairing setup, key learning, identity
fallback, or automatic transport downgrade. RemoteXpc's outer RSD discovery is
untrusted discovery, never device identity authorization.

The existing listener/TLS-PSK/CDTunnel/adapter path is shared through a private
minimal `TunnelSession` trait. Legacy behavior is preserved. The pinned listener
uses the poisoned-on-failure typed RPC and validates a nonzero u16 port without
truncation. Inside the authenticated tunnel, RSD `UniqueDeviceID` MUST exist as
a nonempty string and match the pinned UDID exactly. Missing or mismatched identity
fails closed. Only then is private-field `PinnedDeviceTunnel` constructed. It
exposes service connection through the authenticated adapter and the authenticated
UDID; no legacy-client or raw-adapter conversion is exported.

Structural peer fields are still NOT import provenance. Until foreground
handoff confirmation and producer authenticated-setup provenance are wired and
audited, no application caller may activate this transport. TLS/RPPairing/iOS
physical compatibility remains untested. Native Swift integration, encrypted
handoff consumer, exact identity signing and AppIntent remain UNIMPLEMENTED.

Compile and synthetic tests ran in an isolated build-only copy on web-build
(`/tmp/mirsa-ffi-native-build`) because web's ordinary build targets exceeded
its storage cap. No other worker checkout was edited. FFI cargo check succeeded;
FFI `pinned_device_binding_tests` passed 1 test covering missing/wrong-type/empty/
mismatched/case-changed and exact UDID. Narrow idevice suite passed 27 tests,
including nonzero/u16 listener bounds and malformed listener responses. Existing
nonce-audited core files were not changed. Source fixture
`idevice-ffi/fixtures/pinned-test-only.plist` is generated entirely from declared
fixed synthetic Ed25519 seeds 17 and 19, not device credentials.

The standalone FFI test needs these features due to existing library feature
couplings, not because native self-refresh uses USB, app icons or DVT:
`remote_pairing,ring,tcp,core_device_proxy,xpc,rsd,tunnel_tcp_stack,usbmuxd,core_device,dvt`.
Point the git idevice dependency patch at the matching vendored idevice directory.
The graph for this broader compile is not the previously audited narrow graph;
no claim that the prior independent audit covers the new tunnel integration.
