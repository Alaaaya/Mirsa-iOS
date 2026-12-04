# Mirsa Setup session contract

- Setup keeps its identity (com.alaa.mirsa.setup, "Mirsa Setup", MirsaSetupMode true, 2.5 build 6.1.1). The full Mirsa IPA is downloaded only at install time (latest GitHub release, host allowlist, sha256, 2GB cap, cancellable).
- Keychain service com.aircard.sideloader, account kv.<key>. Reads: shared group (<ApplicationIdentifierPrefix>.com.alaa.mirsa.shared) first if the profile actually grants it, then the old default group. A value found only in the old group is copied to shared; the old copy is never deleted. Writes go to shared when usable and are mirrored to the default group. A missing shared group never blocks sign-in or install.
- No password or full-keychain export into the IPA or Documents. Apple password is never stored.
- iSH handoff schema 1 (.mirsa-handoff-<16hex>.plist, legacy session-for-mirsa.plist): validated, deleted after read. Empty SPD means only the email is prefilled. No re-login-free claim: without a shared SPD reader in full Mirsa, Mirsa may ask for Apple ID again.
- File sharing stays OFF (house_arrest VendDocuments needs it; secrets must not use that route).
- Pairing: aircard_pairing.plist, falling back to airlift_pairing.plist (copied to canonical), plus manual import (written to both names).
- Pairing and Apple cert/session arrive from iSH (receipt only; Setup creates no pairing). Secure cert transfer is not implemented yet and needs a separate plan; no file-sharing route for secrets.
- Sign-in + 2FA stays for the 7-day renewal; 2FA has an explicit cancel; non-2FA prompts (max_certs) are never auto-answered.
