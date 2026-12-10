# Background Renew All, integration HOLD

## Scope and ownership
Worktree /home/kit/background-renew-next, branch mirsa/background-renew-next.
Base 369a0bfc39894ffe52f466eca22ff38276e8562a.
Parent /home/kit/mirsa42-visible and .45 were not edited, built, integrated or delivered by this task.
No publication, CI dispatch, device operation, account operation or inspector/asset change.
Continue silently. Do not send acknowledgments, internal notes or progress/no-change messages.

Committed standalone control work
- 796706a, isolated operation-control module and Cargo test harness.
- bb5500c, fail-closed signing-storage policy and duplicate submission.
- 13fd44f, ignore standalone test build output.
- bd42ad4, normalize outer worker/panic errors using submission state.

Swift/native integration and accompanying tests remain UNCOMMITTED until applicable full compile checks are available. Do not mistake committed control-module coverage for an integrated build.

## Implemented working-tree behavior
Native handles propagate cancellation through session/login/install futures. AFC upload is followed by a gate immediately before installation_proxy submission on both native routes. Before-submission cancellation is cancelled. Cancellation or transport/worker error after possible submission is unconfirmed, never fabricated failure/success or rollback. Outer FFI guarded() errors also pass through the operation state, so a worker panic cannot clear submitted-install uncertainty.

Prompt denial is per controlled operation and checked before ask() dispatches a Swift prompt, including cached certificate callbacks and login 2FA callbacks. Controlled Swift login also passes a deny-only callback. The vendor 2FA/certificate callback paths await the callback in the enclosing future. This is source tracing and mocked/module coverage, not a live expired-session test.

Keychain read/update/add operations use fail-without-authentication-UI during controlled native calls. Swift ensureSession uses explicit no-UI credential reads. Local identity bootstrap and account-ownership rechecks also use explicit no-UI reads, including after a silent restore. Signing-storage failures flag foreground-required; inaccessible keys are not treated as absent. Existing accessibility/group attributes are preserved. No broad accessibility/file-protection migration.

A controlled install requires terminal installation_proxy completion. Native bundle identity/profile expiry are checked before submission. Swift never fabricates a seven-day expiry on controlled renewal. A confirmed receipt clears the unknown-install marker BEFORE validating returned metadata, so malformed metadata reports a known-installed metadata problem rather than permanent unknown state. Known completed apps remain counted as completed if owner cancellation arrives late; the overall coordinator still reports cancellation and stops subsequent work.

Per-app singleflight joins current work. Different app renewals receive busy rather than racing shared state. Cancelling a joined waiter does not cancel another owner's install. Owner cancellation, logout and account switch cancel the native operation. Account generation checks prevent stale metadata/results from being published to a different account. Move/delete for the same app are blocked while renewing.

The existing Renew All intent and BGAppRefreshTask use the coordinator's controlled background path. No new intent or unrelated auto-update pipeline. Notification authorization is not requested from background. BG completion is guarded to run once and expiration cancels work/reports failure. Background containers return foreground-required because their in-place signer has no cancellable transaction.

Self-renewal remains disabled: MirsaNativeRefresh.isReady=false, guard before pending receipt/installSelf, and no legacy default self-install bypass. When due, paused self-renewal makes the aggregate result false even if other apps renew.

## Validation actually performed
On default
- Actual production renewal_operation.rs compiled/executed through scripts/tests/renewal-control/Cargo.toml: 14 tests PASS.
- scripts/tests/test_background_renewal_source.py: 21 source-contract checks PASS. These are not compilation/runtime proof.
- cc -x c -fsyntax-only rust-core/include/airlift.h: PASS.
- rustfmt parsed the changed sideload and vendor install files using --emit stdout; no unrelated formatting rewrite.
- git diff --check: PASS.
- Full offline Cargo test was retried and FAILED dependency resolution before compilation: missing aes-gcm, exit101. Log /tmp/background-renew-full-cargo.log.

On guard, Swift 6.0.3
Compiler /home/kit/injection43-toolchain/swift-6.0.3-RELEASE-ubuntu24.04/usr/bin/swiftc.
Copied test tree /tmp/background-renew-next-tests, not a running service.
- Four changed Swift files pass frontend parse only.
- scripts/tests/test_background_renewal_swift.py executes extracted production operation/singleflight code with mock native/install seams: 9 cases PASS, plus 7 actual extracted receipt-gate outcomes PASS.
- scripts/tests/test_background_renewal_ffi_swift.py type-checks production operation/error/session/login/install wrappers against the ACTUAL airlift.h. Platform UI/error helpers are mocked. PASS. No native linking.
- scripts/test-developer-keychain42.py compiles/executes actual extracted Keychain code with injected Security operations. Explicit/scoped no-UI reads, scoped update/add, locked preservation, attributes and race checks PASS.
- scripts/test-atomic-login43.py compiles/executes production atomic credential code: preservation/failures/corruption plus 250 sequential and 250 concurrent commits PASS.
- scripts/tests/test_saved_developer_identity44.py compiles/executes extracted production methods with synchronized mocks. Existing identity/race checks and two controlled challenge-exit/silent-restore no-UI paths PASS. Its modeled legacy stale native-session limitation is explicitly retained.

Useful commands
CARGO_TARGET_DIR=/tmp/mirsa-renew-control/target cargo test --offline --manifest-path scripts/tests/renewal-control/Cargo.toml
python3 scripts/tests/test_background_renewal_source.py
SWIFTC=/home/kit/injection43-toolchain/swift-6.0.3-RELEASE-ubuntu24.04/usr/bin/swiftc python3 scripts/tests/test_background_renewal_swift.py

No full Apple SDK build, full Rust FFI compilation/linking, simulator install, device install, locked-background completion or actual expired-session authentication test. Do not claim these.

Legacy source suites are NOT passing acceptance evidence. test_native_self_renew.py retains two obsolete assertions (hardcoded bundle-ID rewrite versus the integrated SelfInstallIdentity44.prepare helper; old aggregate expression). native_installed_refresh_source_test.py also references an unavailable historical BASE and foreground-only assumptions. They were not disabled, suppressed or relabeled as passing. New focused tests preserve disabled-self and background-policy invariants independently.

## Read-only source review
A text reviewer read the full integration diff, operation module, native install/proxy body and Swift install body. It found one concrete issue: pending-marker persistence failure threw before the cleanup catch and could block an unsubmitted retry. Fixed by removing the marker and attempting synchronization before that throw; source regression check added. Follow-up review of this correction and terminal-receipt accounting found no concrete new issue. This is source review only, not an independent build/device approval. Review scratch /tmp/background-renew-next-review.txt contains the initial finding.

## Remaining blockers and next steps
Keep integration HOLD, never touch .45.
1. Full dependency-backed Rust FFI and Apple SDK Swift compile/link on an isolated suitable environment. Default and guard were at80% disk; do not launch large dependency downloads/builds there without resolving capacity. Do not change or dispatch .45 CI.
2. Simulator/device tests for locked-after-first-unlock, reboot-locked, actual expired sessions/2FA and certificate limits, expiration during signing/upload/submission, logout/account-switch races, and native terminal response versus cancellation.
3. Unknown installs retain a synchronized durable marker mirsa.renewal.unconfirmed.<id> and cannot be automatically retried. Device reconciliation/explicit safe recovery UI is NOT implemented. Process death before submission or terminal rejection can conservatively leave a marker; do not advertise automatic recovery.
4. Self-renew stays disabled until session preservation is separately verified. Background containers remain foreground-required.
5. Review/resolve stale legacy source tests with the integrated baseline; don't imply whole-suite acceptance from focused seam tests.

No deliverable IPA exists for this branch.
