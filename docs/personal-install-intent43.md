# Imported signing intent boundary

The flat personal_sign JSON now always includes install_intent. The Swift argument defaults to signOnly. Exact accepted typed values are signOnly, freshInstall, updateInstall. pairing_path remains the caller's actual path, unchanged. cached_udid is not installed identity and does not select intent.

SigningQueue supplies an empty pairing path and creates output for later use. CertificateOTA signs output with an empty pairing path and cached device identifier. Both remain signOnly. Neither signing, retained output, nor OTA delivery is an in-place update selection.

The install Boolean in PersonalCertificateSigner requests installing the already signed app afterward; it does not distinguish fresh versus update. AutoUpdateNative's personal recipe branch currently supplies install: true but has no explicit fresh/update argument. This patch deliberately does not map that Boolean to updateInstall. Its installedBundleID recipe and actual current paired lookup would need to be bound to an explicit in-place decision before propagating updateInstall at that call. No new UI or automatic uninstall was added.

SideloadService.install still calls the existing al_sl_install ABI, retaining Rust's real-lookup auto detection. There is no verified explicit fresh/update selection at that Swift boundary, so al_sl_install_intent43 is not called speculatively.

A future verified explicit caller can supply installIntent alongside the actual pairingPath before signing. Rust owns the required paired lookup for freshInstall and updateInstall and must stop those operations when metadata is unavailable; signOnly must not require lookup. This Swift patch does not independently claim those Rust/device behaviors were executed.

scripts/test-personal-install-intent43.py compiles and runs the exact production request expression, not a separately reimplemented payload. It checks JSON round trips for the default and all three intents with empty and actual-format pairing paths, cached UDID independence and existing signing fields. External preparation/profile inputs are fixtures; no device is contacted. The changed full signer file is frontend parsed, not Apple SDK typechecked.
