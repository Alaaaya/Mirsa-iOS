# Security boundaries and honest limitations

No development-server Apple login and no real credentials in tests. No paid
service, secret logging, telemetry, public private-artifact download or production
auth changes. No runtime subprocess, external ELF or WASM. Native cryptography
must already exist in a-Shell; doctor importability is not proof of native API or
iPhone compatibility.

Passwords remain only in RAM during SRP, except explicit approval for exact
legacy transient Setup handoff. They are not part of StateStore schema. Anisette
services receive attestation/device material and client IP, never account
passwords, SRP session keys, Apple tokens or 2FA codes. Changing anisette service
requires new informed consent. V3 provisioning is not implemented, so no service
is contacted through the UI. Public list discovery contacts only SideStore.

GrandSlam URL bag and auth traffic are HTTPS `gsa.apple.com` only. Auth redirects
are refused and no cookies/tokens follow public asset redirects. PBKDF2 iteration
and payload bounds protect against malicious challenge resource exhaustion.
SRP uses pinned `srp._pysrp` RFC5054 SHA256/2048 with username excluded from x.
Server proof is constant-time checked before AES-CBC plist decryption. This core
is not a complete account authentication flow or independently security-audited.

State: Documents/.mirsa-installer, owner-only directory, atomic 0600 files,
nonblocking exclusive lock, path-symlink rejection. This is sandbox filesystem
storage, **not Keychain encryption** and not protected from device backups or
another app/process with the same sandbox access. It is not shared/served.
Refresh metadata cannot silently change Apple account/team/certificate/UDID/
bundle mapping. No destructive certificate revoke, uninstall or identity reset.

Loopback: random port, exact Host/Origin, all API routes Bearer authenticated,
30-minute expiry, JSON/body bounds, no CORS, no cookies, fixed static allowlist,
CSP, no-store and no-referrer. No request logging. Browser token is fragment-only
and removed from URL; no localStorage/sessionStorage. Browser renders server
strings using text nodes. OS/a-Shell diagnostics outside this code are not
controlled. No PiP/foreground guarantee is fabricated.

Archive: canonical relative POSIX paths only, no traversal/absolute/Windows/
colon paths, duplicates/case collisions, symlinks, special files, encrypted
entries, parent-file collisions, large entries or suspicious expansion ratio.
Expected bundle identity and executable presence required. This checks shape,
not Apple code-signature trust. Signing mode refuses nested bundles; download-only
inventory never marks them signable. No untrusted binary/code is executed.

Legacy handoff: exact schema, RSA key/cert matching, private disposable app copy,
secret files0600, finally cleanup on normal success/error/KeyboardInterrupt.
App and signed private IPA must stay inside yielded workspace until installation
completes with a real receiver receipt. No actual signer/install path exists yet.
A process kill/power failure can leave orphan temp files until next locked launch
cleanup. Deletion is unlink, NOT forensic APFS secure erase. Python strings and
library copies cannot be reliably wiped. Unchanged legacy importer retains
plaintext credentials in installed read-only app bundle until updated and marks
its done flag without a trustworthy ACK. Do not interpret that flag as confirmed
Keychain import. These risks are documented, not silently hidden by approval.

Bootstrap ZIP digest protects a downloaded archive, not a malicious installer
script. The latter must come from a trusted HTTPS origin. Local ZIP packaging
contains no device state. Publication/push requires separate approval.
