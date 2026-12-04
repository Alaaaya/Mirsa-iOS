# Mirsa Setup session contract

- Setup keeps its identity (com.alaa.mirsa.setup, "Mirsa Setup", MirsaSetupMode true, 2.5 build 6.1.1). The full Mirsa IPA is downloaded only at install time (latest GitHub release, host allowlist, sha256, 2GB cap, cancellable).
- Keychain service com.aircard.sideloader, account kv.<key>. Reads: shared group (<ApplicationIdentifierPrefix>.com.alaa.mirsa.shared) first if the profile actually grants it, then the old default group. A value found only in the old group is copied to shared; the old copy is never deleted. Writes go to shared when usable and are mirrored to the default group. A missing shared group never blocks sign-in or install.
- No password or full-keychain export into the IPA or Documents. Apple password is never stored.
- iSH handoff schema 1 (.mirsa-handoff-<16hex>.plist, legacy session-for-mirsa.plist): validated, deleted after read. Empty SPD means only the email is prefilled. No re-login-free claim: without a shared SPD reader in full Mirsa, Mirsa may ask for Apple ID again.
- File sharing stays OFF (house_arrest VendDocuments needs it; secrets must not use that route).
- Pairing: aircard_pairing.plist, falling back to airlift_pairing.plist (copied to canonical), receipt check only, with no manual import or pairing creation UI.
- Pairing receipt expects iSH delivery; Setup creates no pairing. Current schema-1 session handoff does NOT transfer a signing identity (certificate plus private key plus profiles). Secure certificate transfer remains unimplemented. A separate authenticated one-time encrypted receiver/importer must be integrated with iSH before claiming the complete handoff flow.
- Sign-in + 2FA stays for the 7-day renewal; 2FA has an explicit cancel; non-2FA prompts (max_certs) are never auto-answered.
