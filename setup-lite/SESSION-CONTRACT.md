Mirsa Setup retains com.alaa.mirsa.setup, display name Mirsa Setup, MirsaSetupMode true, version 2.5 build 6.1.1. The full Mirsa IPA downloads only when installing, through the existing trusted-host, SHA256, exact-size and cancellation checks.

Apple sign-in and 2FA remain available for renewal. No Apple password is stored. Existing Keychain session storage remains compatible, but this does not add a session reader to full Mirsa or promise login carryover.

Legacy Documents session handoff accepts email prefill only, with exact schema-1 fields, an empty SPD dictionary and no certificate field. Nonempty SPD and certificate-bearing plaintext handoffs are rejected. The old plaintext session-restore fallback is removed.

The new Setup-only transfer uses the separately specified HPKE receiver in SECURE_TRANSFER.md. It carries only a certificate, its RSA private key and pairing. No password, Apple token, SPD or provisioning profile crosses this channel. File sharing stays disabled. The trusted paired-device sender uses HouseArrest VendContainer, with no VendDocuments, HTTP or plaintext fallback. Actual development-profile access remains a device-test gate.

Setup must be opened first to publish its short-lived receiver challenge. The sender then transfers ciphertext, and Setup imports it on foreground or recheck. Imported secrets and replay state are committed atomically to a private default-group, non-synchronizing, WhenUnlockedThisDeviceOnly Keychain item. Neither the private receiver key nor imported signing identity enters shared keychain storage or Documents.

The imported certificate must exactly match a DeveloperCertificates entry in Setup's installed provisioning profile. Its private key, team, lifetime and provisioned device must match. Native install revalidates the current profile and compares the actual connected device UDID, account and team before permitting private-key lookup. Existing Mirsa bundle, data and keychain preservation rules and the never-uninstall policy remain unchanged.

Pairing is extracted only for an active install into a protected, backup-excluded Library runtime file, then removed on success, cancellation or failure and at next startup. Known legacy Documents pairing names are removed only after a valid secure replacement has committed. Setup creates no pairing and has no manual pairing-import UI.

Offline validation and CryptoKit interop do not establish real-device HouseArrest, Keychain or Apple service behavior. This branch remains test-build only and must not publish, merge, run on a device or issue an installer command without the separate required approval.
