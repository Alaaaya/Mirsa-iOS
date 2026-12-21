# .66 historical install receipts and the unsupported live-state verifier

Version remains 2.9.14 / 8.544.66. This adds evidence capture, not generic
cellular renewal. Existing Mirsa-only profile renewal is unchanged.

## Exact enabled scope

Only ordinary Apple-account full installs with intent install/freshInstall can
record history. Their existing Swift Wi-Fi/network, tunnel, pairing, signing,
profile and identity authorization gates remain unchanged. Other certificate
install paths, setup, self-update and accepted/queued installation do not mint
a receipt. No relaunch-confirmation implementation is claimed.

Before installation, invalidate the device/bundle/team Keychain entry and confirm
its deletion by readback. Build evidence from the private owned signed snapshot.
Failing to capture evidence never converts an unsuccessful install into success,
and never turns an ordinary successful install into a failed install.

Capture a deterministic complete regular-file content/path/size inventory digest
and every detected Mach-O, including nested apps, extensions, frameworks, dylibs
and executable .bundle code. Reject symlinks, unknown profile-bearing nodes,
oversize/unreadable input, unsupported/missing signatures or ambiguous signer IDs.
Each code slice records its raw signature-blob SHA256, CodeDirectory SHA256 and
algorithm-specific 20-byte CDHash plus signer-certificate SHA256, obtained by
parsing the CMS signer identifier. This is metadata extraction, NOT validation
of the signature, page hashes, certificate chain, resources, or OS installed code.
Unsupported signer identifier forms deny receipt capture, never guess a cert.

For every app/extension profile target, preserve exact complete entitlements as
binary plist, ID, relative path, executable, build/marketing version, profile UUID,
profile SHA256, full profile plist, team/device authorization and certificate set.
Require the profile to authorize all requested entitlements and the actual
executable signer fingerprint, and require unexpired device authorization.
Existing full install authorization/signing remains authoritative; this collector
does not add a new trust anchor.

After the normal InstallationProxy awaited Complete returns successfully, do a
NEW paired-device Lookup on the same authenticated tunnel, never a cached
preflight response. Every expected app/extension needs explicit exact ID, build,
marketing version and complete entitlement metadata. Missing nested metadata is
NOT reconstructed from the candidate or running bundle. Reject extra, malformed,
duplicate or contradictory reported nested targets. Framework/content inventory
is the signed OUTPUT, not an attestation that Lookup enumerates installed code.

Rehash the owned snapshot after completion, requiring unchanged content inventory.
Only then add completion time and write a versioned historical record to existing
device-local Keychain storage; read back exactly before reporting historical_only.
No receipt contents, profiles, certificate bytes, devices or credentials are logged
or uploaded. Failure at any point reports not_recorded and leaves generic
profile-only eligibility false. A historical record is not reused by renewal.

## Explicit blocker and deliberately disabled scope

The paired Lookup reports app metadata, not independently verified installed
code signatures/content. Current supported API surface has no trusted verifier
for arbitrary third-party installed app code and nested signature/resource hashes.
No private API, receipt-derived bool or forged verifier is substituted.

Generic eligibility always returns false, even for a locally read historical
record. With a record the reason is currentInstalledSignatureUnverifiable; without
one it is installReceiptUnavailable. Full Wi-Fi installation remains required.
A historical record can never authorize missing/wrong-team/wrong-device/drifted
state, because there is no positive generic authorization path at all. Full
replacement-profile authorization for generic cellular renewal is NOT implemented
or claimed; it remains unreachable pending an independent supported live verifier.

LiquidGlass is NOT enabled. One Wi-Fi reinstall can seed historical signed-upload
evidence only if completion and fresh exact Lookup succeed. If this OS omits
required nested metadata, no historical receipt is minted at all. This is not proof
of future installed state and not a claim that generic renewal now works.

## Release and verification

The old 50729815183 artifact remains check-only and MUST NOT publish. Both isolated
installer publication holds remain in force. No source.json, in-app feed or website
promotion is authorized before device testing and explicit approval. A new exact
combined-source normal CI is required. Unit tests cover actual receipt/policy code;
the source-order script additionally guards production integration ordering.
No iPhone capture or LiquidGlass behavior has been device-tested.

Review sources are in /memories/tasks/mirsa66-install-receipt-review.md. In
particular Apple's macOS/Mac Catalyst static-code APIs do not establish an iOS
arbitrary-app installed-code verifier.
