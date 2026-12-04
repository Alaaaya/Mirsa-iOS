This artifact discovers Mirsa identities automatically without a fixed signing team. It is a download-only test handoff on mirsa/ish-installer. Downloading does not approve execution. wifi15 is consumed and nothing in this build grants another attempt.

A successful, User-only, unfiltered installation-proxy Lookup is required. One request is bounded by 45 seconds, 16 MiB before allocation and 8192 rows, following tests/FIND-MIRSA-v031.txt. There is no fixed candidate list or substring selection. Every catalog entry must have a valid matching bundle identifier before unrelated entries can be discarded. A single exact original Mirsa identity or the Setup-derived identity with one ten-character team segment is accepted. Known Setup and isolated signcheck apps are not selected. Unknown Mirsa namespace identities, multiple candidates, failed or partial lookups and incomplete metadata stop. Only a complete valid catalog with no Mirsa candidate permits a fresh installation.

For an existing app, the authoritative team is its com.apple.developer.team-identifier entitlement. The suffix does not establish the team. The team must be ten ASCII alphanumeric characters. Optional TeamIdentifier may be absent but, when present, must be a string matching that entitlement. The installed application identifier, main and extension bundle identities, exact app groups, keychain groups and live group containers must be coherent. AppIdentifierPrefix and TeamIdentifier are distinct Apple concepts. This installer deliberately stops with unsupported-app-id-prefix (native UnsupportedAppIdentifierPrefix) when a coherent legacy prefix differs from the team; it does not mislabel this as a team mismatch or attempt a data/keychain migration. The original installed entitlement dictionary is preserved and must be fully authorized by each newly downloaded profile. No missing field is invented.

After the single approved account sign-in, there must be exactly one unambiguous selected developer team. It must equal the discovered installed team before key creation, certificates, device registration, App IDs, profiles, signing or upload. There is no alternate-account fallback. Existing app data is preserved by an exact-identity update and no uninstall is performed.

For a genuine fresh installation, identities are computed only after the account team has been validated. Setup's pinned isideload 0.5.2 policy appends that team to the original main bundle, rewrites the extension under the rewritten main bundle, and uses group.<rewritten-main-bundle>. Setup explicitly selects ExtensionsBehavior::ReuseMain. Fresh signing therefore registers the main App ID, ensures its group and capability, assigns the opaque server applicationGroup string, downloads the main profile once and reuses its exact bytes and complete entitlement dictionary for the extension. Separate extension App IDs or profiles are not invented for this policy. The server group value is not substituted with its human-readable identifier.

For updates, the extension CFBundleIdentifier is read from installed metadata. Only the source-proven main+.liveactivity and main+.setup.liveactivity roles are supported, including the Setup workflow that rewrites extension IDs and its self-update that normalizes only the main ID. Both ordinary independent extension profiles and Setup ReuseMain are supported. Shared-main identity requires equality of the entire installed main/extension entitlement dictionaries, the same validated team, exact groups/keychain relationships and identical encoded main profile bytes. The actual installed extension ID is preserved. Compatible-looking but different extension CMS profiles are rejected. No arbitrary mismatch is accepted. The source IPA extension is mapped to the validated installed role; framework identity is unchanged.

The exact unsigned crash-fix Mirsa input remains CI run 47122150685, SHA256 2231f9bcfc6d2d2e7c34629dc51137071fce2cc7cc9582f0dff25d2f5c0ccf1b. Local signing preserves nested framework and extension signing, CodeResources, CMS, CodeDirectory and profile validation. A private snapshot binds the selected team, target identity, installed state, signed artifact hash and certificate to the independent verifier. The native helper repeats the complete catalog lookup before any staging upload and requires the candidate state to be identical. An app appearing during fresh preparation or disappearing during an update stops the operation.

The one-use sign-in boundary, no retry behavior and explicit revocation-by-name confirmation remain unchanged. No Apple account, device, certificate, profile or revocation action was performed while developing or testing this artifact. Offline tests use synthetic keys, profiles, accounts and device snapshots, with actual network and DNS blocked. A successful local signature test is not a verified physical installation or launch.

Diagnostics show fixed labels and only validated ten-character team values. Arbitrary metadata, identifiers, credentials, paths, tokens, profile contents, certificate subjects and keys are not printed. The prior fixed expected-team diagnostic was intentionally removed because a generic installer cannot presume any user's team.

Acceptance intentionally changes from the previous fixed-team build. Arbitrary valid teams are now accepted only with coherent installed identity and an exact account match. An absent optional TeamIdentifier is allowed. A complete empty catalog is a fresh installation, not an error. Source-proven ReuseMain extensions now retain their full main identity and profile instead of being rejected by an incorrect independent-extension assumption. Missing, failed, malformed, partial, ambiguous or suspicious catalogs never become fresh. Unknown or inconsistent groups, keychains, extension identities and unrelated profile authorization remain rejected.

No merge, release, grant, attempt-marker reset, autonomous retry or execution command is part of this handoff. A later physical attempt requires fresh explicit approval.

December 3 installed identity policy is warning only. The selected account signs the exact uniquely discovered main and extension targets even when old installed signing hints differ. Native iOS compatibility decisions remain authoritative. There is never an uninstall, delete and reinstall fallback or automatic install retry. Bounded discovery and coherent profile, crypto, archive, path and transport safety remain enforced. The superseding policy is documented in NATIVE-PREFLIGHT-POLICY.md in the installer source tree. Downloading this revision does not authorize an account or device attempt.

Native snapshot policy (wifi18): retain the unique recognized Mirsa main, exact device binding, complete catalog flag, bounded extension mapping hints and team/application identity hints. Drop unrelated catalog bulk before the unchanged 64 KiB snapshot cap. Preserve original entitlement equality with a boolean hint so Setup shared-main profile mapping is unchanged. Malformed extension hints and unknown siblings with one main warn only. Unknown-only namespace and multiple mains remain ambiguous, never interpreted as a fresh install. Snapshot overflow prints fixed local snapshot-size diagnostics; the unchanged public reporting schema does not relay optional preflight detail. No uninstall. Physical wifi18 cause is not proven.

December 4 resume policy supersedes no-persistence wording. The existing private signing-key.der is saved before its CSR and is never deleted or overwritten by this change. Recovery checks the selected team's listed certificates, actual certificate validity and local public-key match before any CSR. A contradictory certificate OU stops. A recovered local key is additionally preserved under its public-key fingerprint. No secret state is printed or reported. Interrupted wifi20 provisioning may or may not have created certificates or profiles; this build does not claim otherwise.

A profile is cached atomically only after production CMS/signature/chain, expiry, selected-team, exact bundle, device and selected-certificate verification. Each reuse revalidates all of these checks. Cache identity includes team, App ID, device, bundle and certificate hash. A missing or incompatible cache uses the existing downloadTeamProvisioningProfile request for the existing App ID, not profile deletion or a new manually named profile. An interrupted request can be resumed without discarding keys or other validated component profiles. Malformed or expired material is never used. Main and extension profile identities and Setup ReuseMain mapping remain unchanged. No blind certificate duplicate, automatic revocation, auth retry, lookup relaxation, uninstall, separate .ish identity or new account/device action was introduced.

The launcher starts cat /dev/location only when that device exists, records only its exact child PID, and stops/waits that child on EXIT, HUP, INT or TERM while retaining payload temporary-directory cleanup. Missing location, permission denial and cat startup/read errors are best effort and do not authorize retries or claim background execution. Its Arabic hint requests Always or While Using permission and says to keep iSH open. SIGKILL and OS termination cannot run shell traps. Physical background keepalive is unverified, not guaranteed.

December 4 SIGSYS compatibility correction. The previous timeout added signal.getsignal, then signal.getitimer, then signal.signal and signal.setitimer on the first request. The physical iSH syscall is unproven; getitimer is the first newly executed timer syscall inferred from source order. All signal timers are removed. Synchronous HTTPS transport now applies the remaining 60 second budget to connect, TLS, send, and every underlying response read (headers and body including HTTP errors and trickles). Native DNS cannot be interrupted by this implementation and may exceed 60 seconds; immediately after DNS returns the deadline is checked before any connection or mutation is sent. No worker exists to outlive a timeout, no next operation proceeds, and no request or alternate address is retried. A timed-out remote request may already have been accepted remotely, so existing validated certificate/profile reuse remains essential. Fixed safe operation progress and the existing strict redacted relay are retained. The shell wrapper sends one fixed minimal launcher/dependency-preflight/OSError diagnostic via curl on child exit159, never through the failing Python transport, never captures child output, preserves159 even if reporting fails, and cleans up the tracked location child and workdir. No relay POST is performed in offline tests. Auth flow, reuse policy, native helper, update identity, no uninstall and best-effort location lifecycle are unchanged. Physical iSH compatibility remains unverified until separately approved user testing.

December 4 profile-stage visibility (mirsa/ish-profile-hang-fix). Builds on the signal-free socket-budget transport. Every profile sub-step prints a fixed English line: certificate list/reuse/new request, device check, App ID reuse/registration per role (main app / extension), app group reuse/registration, capability enable/skip, group assignment, and per-role profile cache reuse or download. No identifiers, serials, paths or response values are printed. Read-only developer lookups (listAllDevelopmentCerts, listDevices, listAppIds, listApplicationGroups, downloadTeamProvisioningProfile) get exactly one extra attempt after a timeout, reset or HTTP 502/503/504, with a capped 2 s backoff; account-changing requests (CSR, add, revoke, update, assign) are never resent, and a lost addAppId/addApplicationGroup response is resolved by re-reading the list, not by resubmitting. Existing App IDs and groups are reused as-is; the app-group capability update is skipped when the listed App ID already has it. A certificate whose private key is not on this device is reported and never revoked implicitly; the certificate-limit screen prints a plain scrollback line first and cancels without revoking when unanswered for 180 s. test_ish_syscall_guard.py statically rejects timer signals, itimers, alarm, thread spawning and ctypes in shipped installer Python, because App Store iSH answers unimplemented syscalls such as getitimer with SIGSYS. Logs remain English-only like the existing progress output. Not device-tested.

## Setup route (offline integration, secure transfer blocked)

`run.py --mirsa-setup` selects the stripped Setup input rather than the full
Mirsa input. The source SHA256 is
`b8e62e615d211f2c00ead129a18afeff0bfa604370cad800de1cb726de4a2fe7`.
The base source bundle is `com.alaa.mirsa.setup`; an existing exact base or
base plus a valid account-team suffix is updated without uninstalling. A new
team-suffixed Setup identity is created only after a successful, complete
catalog confirms no Setup app. Full Mirsa catalog and source verification
remain separate. A failed catalog is not evidence of absence.

Installation confirmation is authoritative. A subsequent AFC staging-file
cleanup error is a warning, not an installation failure. Never retry an install
solely because cleanup failed.

### Private handoff schema

The proposed final file is Setup `Documents/mirsa-setup-handoff.plist`.
The schema is a plist dictionary with the following exact root fields.

* `schema`: integer 1.
* `recipient_bundle`: exact installed Setup bundle identifier.
* `created_at`: integer Unix seconds.
* `expires_at`: integer Unix seconds, later than creation and no more than
  3600 seconds after creation. Import must reject expired/future-created input.
* `apple_session`: dictionary with `email` (string), `spd` (dictionary limited
  to `adsid`, `GsIdmsToken`, `sk`, `c`), `token` (app-token string), `team`
  (selected account-team string), and `certificate` (public certificate DER).
* `pairing_record`: dictionary loaded only by the native helper from the
  existing local pairing store, not from user arguments or application input.

No password, signing private key, raw account object, or arbitrary upstream
SPD fields are part of this schema. Never log this file or its values, include
it in diagnostics, or send it to a remote server. The local session input is
atomically replaced with mode 0600 only after a new signing pass succeeds;
encoding failures preserve the previous file. Symlink targets are rejected.

Setup must match its own bundle and selected team, enforce schema/types/size
and expiry, import the session and pairing record into its protected keychain,
then delete the source file, including invalid or expired inputs. Imported
values must not be copied to unprotected preferences or crash reporting.
The 1-hour expiry is an import restriction, not a claim of automatic remote
file deletion or token revocation.

**BLOCKER:** House Arrest provides an AFC Documents stream, but the vendored
AFC API and upstream protocol do not expose chmod/set-file-permissions or a
reliable POSIX-mode verification operation. We cannot honestly guarantee 0600
on a newly uploaded device file. Therefore this branch does NOT upload any
session or pairing secrets and must NOT be described as a working handoff.
A local 0600 file does not guarantee a remote 0600 file. Setup-side import and
secure-transfer cooperation are prerequisites for enabling the transfer.
Do not work around this by writing plaintext first and chmodding later, by
inventing AFC opcodes, or by relaxing the requirement silently.

No real-device install, Apple sign-in, retry grant, merge or release was run
for this integration. Setup app import is not implemented by these installer
changes. The existing stripped IPA has not been rebuilt with an importer.
