# Setup Lite session contract (pending)

- Lite stores Rust session under Keychain service com.aircard.sideloader, account kv.<key> (key mirsa.session.v1), access group <ApplicationIdentifierPrefix>.com.alaa.mirsa.shared, prefix read from Lite's embedded profile.
- Full Mirsa currently has NO SPD session reader. Sharing the keychain group alone does not make Mirsa read it; a separate integration patch in Mirsa is required.
- iSH handoff schema 1 (Documents/.mirsa-handoff-<16hex>.plist) is validated and imported. The current parent writer replaces SPD with an EMPTY dict and drops the certificate, so only the email is prefilled; Lite never claims a login without a restored session. Lite must not enable UIFileSharing if secrets are ever allowed (note: house_arrest VendDocuments needs file sharing enabled on the target, a design conflict to resolve).
- al_sl_restore_session is imported from the dedicated rust-lite header. Certificate-limit handling stops with an error and never revokes a certificate or retains a UI prompt context after login.
