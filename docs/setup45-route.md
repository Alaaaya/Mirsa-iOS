# Setup45 route, private preparation only

## Live investigation, December 10

Fresh public GET of the Setup asset and GitHub release API agree.
Setup is **2.5 / 6.1.1**, not 2.9.7.
URL: https://github.com/Alaaaya/Mirsa-iOS/releases/download/setup/Mirsa-Setup.ipa
Also mirrored in the public feed as https://github.com/Alaaaya/Mirsa/releases/download/setup/Mirsa-Setup.ipa
Size 28306264, SHA256 875a5838a759407065451a554e8918ea03557123d4b639b0a1b9a99e4897816b.
Actual plist: com.alaa.mirsa.setup, MirsaSetupMode true, MirsaBuild 401.
Live feed: https://mirsa-app.mooo.com/apps.json.
The separate latest full Mirsa release remains 2.9.7 / 8.544.2,
SHA256 5ea2237f1e3ef72e754403fea68c018ed78821b897f47462db7a3e05b2f73ed0.

Public tag 2.5 points to 03f016f549cf28a568c22cb59471e446e63a5d5b.
Fetched tag source confirms SetupView calls installSelf without a source.
installSelf copies source ?? Bundle.main.bundleURL.
Thus the shipped full Setup route **clones its embedded build**; changing the
latest full IPA URL/feed does not make this existing Setup install build45.
The separate setup-lite experiment DOES use releases/latest, but it is not
the public 28 MB Setup binary. Do not modify or deploy that experiment for this request.

Evidence outside git: default /home/kit/setup45-evidence/public-setup-proof.json,
public25-AppsStore.swift, public25-SetupView.swift and public-setup.ipa.
This identifies public distribution, NOT the user's actual installed package.

## Minimal direct45 preparation

scripts/prepare-setup45.py selects an independently verified **8.544.45 full IPA**
by mandatory exact SHA256, actual main and nested build checks and caller-supplied
full source revision. It derives an UNSIGNED TEST Setup from those exact bytes.
It uses the existing full Setup clone-self flow rather than adding a new downloader.
No runtime Swift/Rust edits. No workflow publishing changes.

Only main/nested bundle plists are rebased to com.alaa.mirsa.setup,
containing-app references are mapped, main MirsaSetupMode is enabled,
main-only mirsa-container URL ownership is removed. Profile/signature resources
are stripped because this derived test artifact requires external signing.
All executable bytes, inspector assets, other resources and version numbers
are retained byte-for-byte. Input never modified, outputs never overwritten.
It performs no network requests, account/device actions or production publication.

The caller must first independently establish final CI success, exact source revision,
artifact SHA256, CRC and release gates. This script's receipt explicitly does NOT
attest CI success. No production asset was created or promoted during preparation.
There is intentionally no placeholder45 URL or manifest pin.

Usage once independently verified (not a user/device command):
python3 scripts/prepare-setup45.py VERIFIED_MIRSA45.ipa NEW_UNSIGNED_TEST_SETUP45.ipa
  --sha256 FULL_VERIFIED_SHA256 --build 8.544.45 --source-revision FULL_VERIFIED_COMMIT

## Identity and current-device blocker

Source is frozen build45 b0d0931f75ae93c6429575830037f355344d4243.
Existing SelfInstallIdentity44 Setup fresh route derives the team at runtime.
AppsStore passes freshInstall for Setup, updateInstall for the running full Mirsa.
Native installation lookup refuses a fresh install if the target already exists.
This preparation intentionally does not weaken that rule or silently make Setup
overwrite an existing app. A device with an already installed full Mirsa may require
the existing full Mirsa update route, or a separately reviewed paired installed-target
update route. It must NOT be called a verified in-place Setup update.

We do not know the actual installed bundle, extension IDs, team or keychain groups.
The purported signed43 upload was byte-identical to the original unsigned43 and is
not evidence of installed identity. Do not request43 again, uninstall anything,
clear Keychain, replace certificates or infer identity from public unsigned IPA.
No phone command is ready from this investigation alone.

## GrandSlam 503

Current source rust-core/vendor/isideload/src/auth/grandslam.rs uses the
Apple URL bag https://gsa.apple.com/grandslam/GsService2/lookup.
apple_account.rs obtains gsService from that URL bag for init/proof requests.
The 'Received error response from grandslam' context comes directly from
HTTP error_for_status in plist_request, distinct from anisette-data generation
which precedes it. Therefore a GrandSlam HTTP503 is a service unavailable
response at that stage, not evidence of an incorrect password.
Exact device response URL is not established without sanitized device diagnostics.

Existing retries cover HTTP429 only (when retry_limit is present);
the login-init resync path is for a structured anisette hsc434 response.
No source-confirmed HTTP503 retry/fallback in this path.
Do not retry stateful proof requests blindly or change endpoints as a workaround.
No account login request was made during this investigation.

## Tests

python3 scripts/test-prepare-setup45.py: 8 PASS.
python3 -m py_compile for both scripts: PASS.
git diff --check: PASS.
Tests exercise actual archive conversion, unchanged source/executables/assets,
nested mapping, digest mismatch, old build rejection, existing output preservation,
traversal and symlink rejection, foreign nested IDs and mismatched nested builds.
No Apple SDK compile or device runtime claim (no runtime code changed).

## Runtime existing-target resolution (local candidate only)

Setup's installSelf now sends the narrow `setupInstall45` intent. The running
Setup still derives the generic target from its actual profile through
SelfInstallIdentity44; normal Mirsa continues explicit updateInstall unchanged.
No team, application prefix, keychain group, or installed identity is supplied
by a release manifest or assumed from the marketing version.

Native capture queries paired installation-proxy Lookup for the computed main
and nested IDs before device registration/signing. Successful absence selects
fresh only if no orphaned requested nested node was reported. An existing main
selects update only with explicit Entitlements including both group arrays,
matching declared IDs and team, and an explicit complete PlugIns inventory equal
to the candidate inventory. Missing PlugIns or group fields fail closed rather
than treating missing fields as empty. Conflicting duplicate top-level/plugin
metadata is rejected. This can stop on iOS metadata formats not yet supported;
it is not a claim that a real device exposes those fields.

The existing profile-constrained signing planner preserves observed main and
nested application identifiers and groups only when the selected actual
profile grants them. The final Setup preflight consumes ONE Lookup response
for strict route/inventory comparison AND signed identity/group comparison.
A previously absent target appearing, installed target disappearing, inventory
change, lookup error, or identity conflict stops before upload. OS signature,
profile/device authorization and trust remain enforced normally. No uninstall,
keychain reset, login reset, certificate replacement, or profile bypass exists.

Changed runtime files are ios-app/Apps/AppsStore.swift,
ios-app/Apps/SideloadService.swift, rust-core/src/install_identity.rs,
rust-core/src/install_signing_snapshot.rs, rust-core/src/sideload.rs and the new
rust-core/src/setup_install_route45.rs. Production-module offline tests use
scripts/test-setup-runtime45.py and tests/SetupRuntime45Tests.rs. This extracts
unchanged production identity/authorization definitions for a small Rust
harness, compiling the actual selector, snapshot methods and profile planner.
It does not replace a full iOS SDK build or a real paired-device test.

Public old Setup 2.5 build 6.1.1 clones itself; changing the full-app feed alone
does not upgrade its install executor. The new Setup executor must first be
built/verified and then installed using the user's existing supported signer.
No public URL, release/feed, installed device, or account has been changed.

## Independent review corrections

Setup validates entitlement application/team identifiers individually before
corroborating them. Every explicitly present root ApplicationIdentifier and
TeamIdentifier must also parse and match; a single-element TeamIdentifier
array remains supported. Malformed explicit values never fall back to another
metadata location. This stricter parser is local to Setup route selection.

Before signing, Snapshot now keeps the relative path paired with the mapped
bundle ID for the main app and each non-framework nested app/extension.
Final preflight builds the same map from the actual signed inventory used for
identity/profile authorization and compares it before upload. A child relocated
from PlugIns/A.appex to PlugIns/B.appex stops even with unchanged ID, groups,
team and Lookup metadata. Framework nodes are outside this installed-app
identity inventory, as before.

scripts/test-setup-runtime45.py now compiles/runs 32 offline Rust tests, including
malformed entitlements with valid root metadata, malformed/conflicting root
metadata with valid entitlements, valid corroboration, and same-ID relocation
for both fresh and update routes. Packaging tests remain 8 PASS. This extracted
harness is not a full SDK build. A local full-crate offline cargo check stops at
missing cached aes-gcm before compilation, and no iOS SDK is available here.
