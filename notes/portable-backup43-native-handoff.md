# Native portable backup integration (43)

All changes on mirsa/backup-native43 in /home/kit/mirsa43-backup-native. Integrate this branch atomically, never ownership helper alone.

## Startup and writer ownership

mirsa_swift_main configures/requires synchronous transaction recovery before MirsaApp.main and any SwiftUI store property initialization. Failed recovery keeps native stores unopened and presents a blocked view; its URL handling, background presenters and startup tasks remain disabled.

PortableBackup43Ownership gates native mutation leases across async work. Native library/tweak imports, delete/persist, browse migration, icon extraction, draft writes, PersonalSigningOperation, queued install, auto-update and OTA flows are fenced. Strict draft flush is completed before exclusive backup access.

Parent owns PersonalCertificateView.swift. Apply /tmp/mirsa43-backup-signing-lease.patch to PersonalCertificateSigner.signWithConsent in the parent integration, retaining the lease over awaited worker execution and encryption-consent retry. This file is intentionally untouched here. Helper API is beginMutation()/endMutation(token). Do not ship the native fence without the parent sign hook.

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

On guard with Swift 6.0.3, production core has 75 runtime checks passing, explicit settings 13, inbox 23 (including fresh-process pending reads), ownership 22 and strict production draft writer runtime. Modified Swift source parses successfully, including native host/UI and writer callsites.
This is NOT Apple SDK typechecking, CryptoKit runtime validation, iOS/provider testing or a verified IPA. Parent must run native Apple SDK build and the native recovery envelope harness, then test local Files export/import, provider cancellation/failure, signing-vs-backup conflict, interrupted startup recovery and live-editor reload on device. No IPA delivered by this integration task.
