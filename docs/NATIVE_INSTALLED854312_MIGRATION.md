Installed-lineage disabled candidate

Base 0f583491ce1b0a5ba107eb5f2dab2ad72f7ff895, branch
mirsa/launch-error-recursion-dec3. CI47122150685 artifact source-revision
matches that SHA. Artifact CFBundleVersion8.543.12, marketing version2.9.7,
SHA2562231f9bcfc6d2d2e7c34629dc51137071fce2cc7cc9582f0dff25d2f5c0ccf1b.
Historical aea7923c is a worker identifier, NOT a Git revision.

Old branch preserved at c4e8221ab01bf5d384ca89b5c9f89363b6a798ab.
Dirty UI patch separately backed up with verified SHA256.
No old AppsView/AppsIntents files transplanted. Installed streaming
Mach-O reads, sealed descendant signing and crash-error sanitization retained.
Rust module declarations and authorized visibility applied manually.
Vendored pinned/nonce-poisoning sources are the previously frozen sources.
No live transport, authority, Keychain integration or runtime activation.

New installed-lineage scoped Cargo tests passed98,0failed,182filtered.
This includes the28offline boundary tests; counts must not be added.
This is Linux scoped testing, not Swift, full regression or device clearance.
Cargo.lock regenerated against the INSTALLED manifest, not copied blindly.
Historical evidence documents retain historical SHAs and do not grant runtime
clearance or claim that old-lineage CI validates this source.

UI is separately scoped and SWIFT UNCOMPILED until parent macOS CI.
No concrete OTA iOS rejection callback exists; no inferred device-profile
hint or fake callback is added.

UI/intent source-only change, authorized uncompiled exception

The EXISTING Apps-tab Apple ID card renewal control, existing
RefreshAllAppsIntent and RefreshAppsIntent identifiers, and existing guide's
Try-now control use MirsaRenewalCoordinator. No new AppIntent or settings
section. Existing single-app intent remains byte-for-byte unchanged.
Existing Renew Mirsa Apps action keeps its identifier and withinDays input;
its foreground behavior and returned Bool change explicitly.
Renew All Apps keeps notification delivery and detailed managed-app results,
plus container resigning. Overall result is false while self is unavailable.

IMPORTANT installed-source conflict discovered and closed for these entries:
refreshAllDetailed(withinDays: nonnil) previously called generic installSelf.
A default-preserving includeLegacySelf parameter is now explicitly FALSE from
the shared coordinator, so these entries cannot silently take that route.
Other pre-existing callers retain their behavior; no unrelated legacy
self-install route is claimed secured or disabled by this change.

MirsaNativeRefresh.isReady remains false; its method always throws
NOT_CONFIGURED. No credential reads, secret transfer, target capability or
install invocation was enabled. Coordinator's app operations are pre-existing
user-triggered operations, NOT a self-renewal fallback.
Both reused renewal intents explicitly request foreground. This is a behavior
change, not a promise of background/locked-phone automation.

The EXISTING DailyRefreshShortcutView sheet and clipboard recipe share the
same 16 five-language copy entries. The recipe retains the connection/wait
sequence and 03:00 daily schedule but explicitly explains foreground,
NOT_CONFIGURED, optional 30-second wait not proving completion, and manual
VPN disconnection. No automatic VPN cleanup or unattended guarantee.
Clipboard contains instructional text only, never credentials.

All certificate UDID read/profile/manual-save/clear setup UI removed from
both screens. Full installed certificate card ForEach block compares EXACTLY
against base0f583491, including its existing saved-UDID display/validation.
Certificate backend preceding removed view compares EXACTLY against base.
No signing/profile checks changed and no fake iOS rejection callback.

12 Python source invariants pass. These are source comparisons only, NOT
Swift compilation, UI execution, runtime security or device clearance.
All changed Swift remains SWIFT UNCOMPILED until parent macOS CI.
