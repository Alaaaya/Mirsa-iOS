# Native portable backup integration (43)

Atomic integration branch mirsa/backup-native43-atomic in /home/kit/mirsa43-backup-atomic, based on parent d700785. Original component branch mirsa/backup-native43 is not the final integration range. Integrate this branch atomically, never ownership helper alone.

## Startup and writer ownership

mirsa_swift_main configures/requires synchronous transaction recovery before MirsaApp.main and any SwiftUI store property initialization. Failed recovery keeps native stores unopened and presents a blocked view; its URL handling, background presenters and startup tasks remain disabled.

PortableBackup43Ownership gates native mutation leases across async work. Native library/tweak imports, delete/persist, browse migration, icon extraction, draft writes, PersonalSigningOperation, queued install, auto-update and OTA flows are fenced. Strict draft flush is completed before exclusive backup access.

Parent owns PersonalCertificateView.swift. Apply notes/portable-backup43-parent-signing-lease.patch (also copied to /tmp/mirsa43-backup-signing-lease.patch) to PersonalEncryptionWarning.signWithConsent in the parent integration, retaining the lease over awaited worker execution and encryption-consent retry. This file is intentionally untouched here. Helper API is beginMutation()/endMutation(token). Do not ship the native fence without the parent sign hook.

## Native host

Signing settings links to PortableBackup43NativeView. Export chooses explicit native project/addition IDs and separately security-scoped/coordinated ordinary files. The browser defaults to settings only; project lists/workspaces toggle together. Export creates curated temporary native snapshots, never points the generic exporter at a vault or whole application container.

Archive inspect verifies ALL entry digests and exact byte length before exposing incoming library/addition indexes for confirmation. Restore derives IDs from the incoming archive, not this device's selected exports. The validation factory freezes those incoming IDs and manifest path sets while exclusive access holds. General files restore into Documents/PortableFiles43; pending settings stage in ApplicationSupport/MirsaPortableSettings43.

Native schema validates and canonicalizes real PersonalLibraryApp, PersonalProjectDraft and IPATweak types. Unsupported overlay/sound/profile resources reject. Index merge preserves unrelated native records; per-ID filenames and references are checked. Copied additions remain inert, without injection or installation.

After committed restore, apply/consume pending allowlisted preferences, update the live language store, strictly reload both native stores and notify open editors. Failure poisons ownership until reopen rather than allowing writes from stale state.

## Deliberately not enabled

Existing managed backups remain unchanged.
No app group entitlement/capability is invented. The private share-extension template is not a live target and is not enabled without an actual provisioned group.
Private-certificate recovery encryption exists as isolated source but no production network recovery service or working secret-recovery UI is claimed/enabled.

## Verification

On guard with Swift 6.0.3, production core has 78 runtime checks passing, explicit settings 13, inbox 23 (including fresh-process pending reads), ownership 22 and strict production draft writer runtime. Final native-schema adapter has 57 real-Codable/transaction checks; the aggregate host snapshot pre-write budget has 8 actual-production-helper checks. All were rerun personally on the final atomic worktree mirror with Swift 6.0.3. Modified Swift source parses successfully, including native host/UI and writer callsites.
This is NOT Apple SDK typechecking, CryptoKit runtime validation, iOS/provider testing or a verified IPA. Parent must run native Apple SDK build and the native recovery envelope harness, then test local Files export/import, provider cancellation/failure, signing-vs-backup conflict, interrupted startup recovery and live-editor reload on device. No IPA delivered by this integration task.

## Parent hook and resolved integration conflict

The tracked patch adds beginMutation immediately on entry to PersonalEncryptionWarning.signWithConsent and defers endMutation. Scope encloses the first awaited signOnWorker, the encryption confirmation, and the retry worker. DispatchQueue workers complete their continuation before the async frame exits, so cancellation does not release the lease while synchronous signing still runs. Outer PersonalSigningOperation, queue install, automatic update and OTA operations also retain their own leases through final publication.

The sole conflict against d700785 was PersonalProjectDetailView draft.onChange. Resolution keeps cancelReplacementDiscovery() FIRST, then the restoredDraftBaseline equality short-circuit, then normal draft scheduling. Both cancellation protection and no-autosave-on-restored-editor semantics are preserved.

Apply the entire atomic range and tracked parent patch before compiling or publishing. Do not test or ship intermediate helper commits. PersonalCertificateView remains parent-owned and unchanged in this branch. Check patch applicability with git apply --check notes/portable-backup43-parent-signing-lease.patch.

Schema component owner was 3a0857ad, complete. Exact original schema commits 9bba20e and e4c7a93 have been integrated as 67855e3 and 746ea9a. No pending schema work remains.

Both native curated copies and their combined settings/ordinary-file output are bounded before writes (512 MiB total, 128 MiB/file, 10,000 files); partial snapshots clean up on failure. All portable runtime suites including actual CryptoKit envelope tests are now wired into final-bundle25.yml. That workflow still requires a NEW dispatch after this entire integration plus parent hook; the earlier d700785 native CI did not contain this backup code.

Final source integration command is git cherry-pick d700785..mirsa/backup-native43-atomic, followed by git apply notes/portable-backup43-parent-signing-lease.patch. Apply the range as one integration unit, not helper-only. Verify the parent-owned patch before native CI. This task delivers source integration, not an IPA, and has not waited for artifact production.
