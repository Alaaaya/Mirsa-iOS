Mirsa Setup Lite native core

Only tunnel connection, Keychain callbacks, Apple login/2FA, session restore,
bounded ZIP extraction and sign/update-install are exposed. No uninstall, exploit,
personal-signing or broad device-tool entrypoints. Headers are in include/.

The MIT isideload 0.5.2 fork keeps the intended main identifier unchanged, disables
special-app pairing injection, and passes explicitly preserved keychain groups to
signing only if the downloaded profile authorizes them. Existing patched idevice
and apple-codesign-quick stay referenced without edits.

Restoration contract is JSON schema 1 with email, team, created_at Unix seconds,
spd base64 of a binary plist dictionary, and optional bundle. No password or
certificate is accepted. SPD must contain adsid/GsIdmsToken string and sk/c data.
Empty dictionary handoffs explicitly fail before network authentication. The
current iSH Documents handoff intentionally contains empty SPD and can only prefill
email. This does NOT deliver no-relogin integration into current full Mirsa.

Session and anisette/certificate persistence use Swift callbacks. Every write
is read back to detect failed Keychain storage. Swift must use its dedicated
Keychain service, not UserDefaults or files. Restored team must match this app's
actual embedded profile. Full Mirsa must implement a separate secure reader before
any future session handoff to it can be claimed.

Installed lookup failures never become fresh installs. Main targets are canonical
Mirsa or its team-qualified ID only; setup bundles are not targets. Multiple
candidates, missing installed entitlements, team/prefix conflicts, and unknown or
ambiguous extension mappings fail explicitly. PlugInKitPlugins metadata is required
to preserve installed extensions; if iOS omits it, updating an app with extensions
is blocked rather than silently renaming them.

Local validation performed: cargo metadata --no-deps --offline and
cargo generate-lockfile --offline. No local large build on WEB per disk policy.
cargo fmt is unavailable in WEB's installed stable toolchain. Compile/tests and
arm64 archive size remain pending the caller-owned macOS CI. No device run.

Crypto requests ring only in Setup and its vendored signer. The broad idevice-ffi
dependency and pairing-creation FFI are removed. Only copied private async tunnel
helpers and explicit idevice service features remain. HTTP uses TLS-verified
HTTP/1.1 with UTF-8 responses; unused HTTP/2, charset-conversion and system HTTP
proxy support are disabled. This does not disable the device VPN route.
