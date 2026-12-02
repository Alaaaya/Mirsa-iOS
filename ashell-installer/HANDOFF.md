# Exact existing Setup handoff, inspected current app

Current app reference `origin/mirsa/reloc-arabic-fix28` at **d8b7d62**. Installer
branch base **f58db73** has the same relevant sender, receiver and FFI storage.
No application changes or new URL/import route have been introduced.

## Producer and receiver

`ios-app/Apps/AppsStore.swift:1083-1094`, `installSelf`: remove old payload in
**private copied .app**, then for Setup only write `Keychain.exportAll()` JSON to
`MirsaHandoff.json`, copy `PairingController.pairingFilePath()` to
`MirsaHandoff-pairing.plist`. This happens BEFORE signing. The a-Shell serializer
uses that exact wire format directly for Mirsa, never installs Setup.

`ios-app/Apps/AppsStore.swift:105-127`, `importHandoffIfNeeded`: non-Setup Mirsa
loads bundle-root JSON as `[String:String]`, imports each Keychain item, copies
bundle pairing to Documents `aircard_pairing.plist` if absent. Flag
`mirsa.handoff.done` is set even if a copy/import failed; this is NOT a trustworthy
ACK. `ios-app/MirsaApp.swift:37` invokes importer on startup.

`ios-app/Apps/SideloadService.swift:10-65`, Keychain service
`com.aircard.sideloader`, generic password items. Dictionary key is
`kSecAttrAccount`; UTF-8 string value is `kSecValueData`. Import uses
`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
FFI callbacks at `SideloadService.swift:150-156` add `kv.` before each Rust storage
key, and remove no other characters. Rust `SwiftStorage` in
`rust-core/src/sideload.rs:88-113` forwards unchanged strings.

## Actual current Rust dependency, not just local engine vendor

Current `rust-core/Cargo.toml` uses registry `isideload 0.5.2`, no patch for that
crate. `rust-core/Cargo.lock` checksum
`7cab6348bffd8f32c9358b80c8723bc1da45ad97b0c1f30a1533ade22d4d9496`.
Downloaded that exact registry archive and verified its SHA256, then inspected
`src/sideload/cert_identity.rs`, `src/util/storage.rs`,
`src/anisette/remote_v3/{state.rs,mod.rs}`. Local engine vendor differs in a
certificate retrieval error/refresh policy, NOT these serialized key formats.

`cert_identity.rs:225-245`: SHA256 of **exact UTF-8 email bytes**, lowercase hex.
NO trim, Unicode normalization or lowercasing. `User@Example.test` is a different
storage key from `user@example.test`. Current `rust-core/src/sideload.rs:215`
passes email unchanged from Swift. Current `AppsStore` saves same email used for
login. Python must not normalize email between initial signing and handoff.

Keychain dictionary fields

```
appleid.email = exact email string
appleid.password = password string (only approved transient Setup handoff)
kv.<sha256(exact_email_utf8).hexdigest()>/key = base64(PKCS8_DER_RSA_PRIVATE_KEY)
kv.anisette_state = base64(XML_PLIST)
```

`rsa::pkcs8::DecodePrivateKey::from_pkcs8_der` expects unencrypted RSA PKCS#8 DER,
not PEM, PKCS#1 or P12. `retrieve_private_key` generates RSA 2048 when absent.
Serializer loads the key using bundled cryptography, verifies RSA and certificate
public-key equality, canonicalizes PKCS#8. **Certificate alone is insufficient**.
It does not imply certificate is Apple-issued/active; that needs Apple developer
session/provisioning checks which this preparation build does not implement.

Anisette XML plist has `keychain_identifier` Data of exactly 16 bytes and
`adi_pb` Data for provisioned state (`AnisetteState` serde names are snake_case).
Rust provider `mod.rs:223-248` decodes with plist and stores XML via
`store_data`, which base64-encodes the bytes. Serializer supplies both or neither,
never fabricates ADI data. No Python token fields are smuggled into this format.

Certificate, provisioning profiles and an authenticated Apple token are NOT
separate saved fields in this existing dictionary. Rust holds AppleAccount and
DeveloperSession in RAM. `AppsStore.swift:354-377` stores email+password and on
cold launch `ensureSession()` signs in again, then Rust finds matching Apple
certificate by public key. A Python token-only state is NOT a compatible login.
Partial key+pairing handoff without password cannot claim unchanged self-refresh.

## Explicitly approved risk and implemented boundary

Alaa subsequently approved the **exact Setup password handoff**, overriding the
initial no-password-storage rule for this one transient flow only. Password must
otherwise go only to direct Apple SRP authentication. No real developer-host
login, third-party password sharing, HTTP secret export, logs, telemetry, public
IPA, clipboard, or account state persistence is permitted.

`mirsa_ashell.handoff.serialize()` builds bytes in memory. `transient_workspace`
embeds exact files before signing in a private disposable app copy, with explicit
approval argument. The caller MUST sign/install within context and place every
signed IPA under its yielded workspace. `finally` removes payload/app/IPA on
normal success, failure and cancellation. Original signing identity stays intact.
Caller must hold state lock; next launch removes only strictly named owned
private orphan workspaces after an abnormal process kill. Process kill or power
loss cannot execute cleanup, and unlink is NOT secure APFS wiping. Python
immutable strings cannot guarantee forensic memory erasure. The installed
legacy app bundle also retains plaintext payload until updated; unchanged
receiver cannot securely erase its read-only bundle or authenticate completion.
These risks remain even with temporary a-Shell files removed.

This module is fixture-tested only. There is **no completed installation pipeline
or automatic full-session handoff** in this build, and no HTTP endpoint emits
these bytes. Capability remains false. No new import route is proposed. No
secrets or signed private IPA were generated from an actual Apple account.
