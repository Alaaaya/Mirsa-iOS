# Native token handoff integration gate

Baseline is 369a0bfc39894ffe52f466eca22ff38276e8562a (published Mirsa 45 source), not installer c027aed. Isolated branch mirsa/token-handoff45-dec11. Source commits are pending parent relay. Do not import unfinished worker files.

## CI recipe after exact combined HEAD authorization

Use .github/workflows/final-bundle25.yml from this baseline. Do not use unsigned-ipa.yml, which restamps 8.534.1, or precise-build.yml, which rebuilds inspector assets.

Parent reserved release build 8.544.46 for this integration; parent coordinates other feature owners before publication. Read-only GitHub audit on Dec 11 found self-update45, unique-features, unique-crashes and setup612-from45 all still declare 8.544.45. This is not an allocation lock. Recheck immediately before authorized dispatch. Marketing version stays 2.9.7. Stamp all app/extension build numbers with the official stamping path; do not modify product identities.

Authorized dispatch recipe must use test_build_only=true, compile_only=false, inspector_assets_only=false, exact_launch_diagnostic=false. This runs the device job including its Rust lib tests and fresh iOS static library build, UIKit fixture execution and actual application compile. test_build_only deliberately omits the broad unrelated simulator/backend jobs, so it is NOT receiver runtime clearance. Run OTA client tests at exactly the same combined SHA and add explicit receiver hosted-runtime tests before claiming receiver clearance.

Never invoke the inspector-assets job. Keep live-edit and ios-app/LiveEditAssets and InspectorAssets byte-identical to baseline. Expected MirsaLiveEdit.dylib SHA256 is d88039b80bc2ddd21c328c909f5e1a6e678902511cbc01e5048579d9334224eb. Existing official workflow verifies committed proof and package bytes without rebuilding inspector in the device job.

## Narrow merge ownership

Receiver owner supplies MirsaTokenHandoff files, MirsaApp entry and minimal AppsStore hooks. Rust owner supplies token-session implementation, stage/validate/commit/discard FFI, header and SideloadService adapter. Review explicit changed-file list before each cherry-pick. Reject all inspector changes, installer snapshots, unrelated native features and changes that overwrite newer baseline behavior. Python producer is separate and is not needed in the native source tree.

## Required validation matrix

* Frozen protocol vector agrees across Python and Swift, including canonical AAD and full transcript fingerprint.
* Exact runtime bundle, application-identifier, keychain group and team bind envelope; no hardcoded account/team.
* Bootstrap device hash is an untrusted producer claim, not native UDID attestation. Mandatory independent full 64-hex fingerprint comparison and explicit foreground approval.
* Reject malformed, stale, replayed, oversized, wrong-recipient, wrong-key and failed-AEAD inputs with no account changes.
* Stage validates Apple developer session using read-only APIs. No password login, CSR, certificate creation, revocation, install, device action or publish in tests.
* Commit only after user approval and successful validation. Discard and cancellation preserve existing account/keychain. Keychain write failure must not activate a new account. Relaunch restores imported token with read-only validation before credential guards and does not auto-create certificate.
* Genuine AppsStore account UI publication happens only after validation. Missing certificate is not equivalent to failed authentication. Existing password login and certificate-bearing accounts retain behavior.
* Run existing atomic-login, developer-keychain, saved-developer identity, self-install, Setup45 route, OTA manifest, retained proof and update-signing privacy regressions.
* Real Swift compilation, full Rust lib tests, fresh aarch64-apple-ios build and package SHA/ZIP/identity/frozen-asset checks are mandatory. Linux source guards alone are not native runtime clearance.

## Installer identity audit

Current Python producer run.py declares UPDATE_MODE=True. Thus BASE=com.alaa.mirsa.signcheck is inactive standalone fallback, not active update identity. The active path chooses update_plan.bundle from complete installed catalog; sign.sign_ipa requires input source root com.alaa.mirsa and maps to the chosen installed target. update.candidate accepts exact com.alaa.mirsa or one 10-character team suffix, but not com.alaa.mirsa.signcheck.TEAM. Tests must distinguish both histories and the exact installed app before claiming in-place compatibility. Preserve installed keychain group and extension mapping and never uninstall. Source mapping is not proof of actual iPad identity or successful device update.

## Current gate

Rust 4dce6a72 integrated as 896047b4. Receiver patch SHA256 642cb3f8515c5f0c2387c7d93ba0a3499162059da85ef03fc9cfd57a1e27f5d3 applied against latest45, preserving account-generation/login and startup guards. MIRSA_TOKEN_HANDOFF_FFI now enables both receiver and real adapter together. The existing OTA client workflow also selects both new receiver XCTest classes at the exact combined SHA. Native compilation and test execution remain pending. Local atomic-login, developer-keychain and self-install runtime harnesses cannot execute without swiftc; this is not a passing result.

Latest scope is automatic first-run pairing and Apple session transfer into an installed app ready for real installs. The reviewed receiver currently requires explicit receiving and full fingerprint approval, and transfers no signing certificate/private key. Thus this patch is not yet proof of automatic readiness and must not be published or presented as complete. Do not bypass genuine signing requirements or request a new certificate merely to hide a prompt. Manual pairing import and manual native login are already confirmed working on the user's device and must remain untouched.

Full-plist debug redaction d836 is not applicable because this baseline already lacks that dump. Frozen inspector remains unchanged. No production deployment, publication, device action or cleanup is authorized. Combined native CI is authorized; reserved 8.544.46 requires ownership recheck before dispatch.
