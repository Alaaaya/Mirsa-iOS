Mirsa a-Shell local-device transport

Protocol modules derive from pinned BariStore revision c0b19f9c6820eceaa6242dafcbfd4b9f8a790764, MIT. See LICENSE.BariStore and ATTRIBUTION.md.

Only explicit pair(state_dir, emit_code, on_event=None) starts new pairing. emit_code receives the PIN string. on_event receives (kind, value), currently waiting and paired with None. State must be an absolute private directory. The authenticated host and peer record is saved atomically as pairing.plist with mode 0600. Missing, invalid, or stale records require an explicit re-pair, never an automatic fallback. The record contains pairing secrets in a permission-restricted plaintext plist, not an encrypted vault or iOS Keychain. File mode does not promise protection from Files access or device backups.

Network discovery uses the reference netinfo parser, including IPv6 interface data. Its only command bridge is the exact a-Shell built-in ['ifconfig'], guarded by TERM_PROGRAM=a-Shell and an eight-second timeout. No route command or arbitrary native executable is used. Tests may inject network data. No ctypes ABI assumptions are needed.

This port does not include the reference picture-in-picture helper. iOS may suspend a-Shell when the user opens Settings to pair. Neither foreground nor background survival is guaranteed, and there is no automatic retry. Hark review and an explicitly approved physical a-Shell test are required before any claim of working device pairing or installation.

open_transport(state_dir, on_progress=None) is a context manager yielding DeviceTransport after one bounded dynamic-port discovery pass and authenticated pair-verify, TLS-PSK, CDTunnel, IPv6 inner TCP and RemoteXPC RSD. snapshot() returns the compact baseline plist-compatible dict. Add selected_team, target_bundle, artifact_sha256 and certificate_der after signing. Call transport.bind_artifact(ipa, snapshot) and transport.install(ipa, snapshot) on the same instance. Install is one-shot, never uninstalls, and treats lost or malformed status after the install request as an unknown outcome with no retry.

Progress callbacks receive frozen ProgressEvent values with phase, done, total, chunk, chunks, percent and status. InstallResult exposes confirmed, outcome, cleanup_warning, warnings and handoff. Handoff is skipped because no reader was added to Mirsa. Errors expose only bounded classifications and do not return peer payloads, PINs or pairing secrets to logs.

Offline tests include complete loopback encrypted wire session and teardown, SRP peer-signature validation, pair-verify identity/signature/state/tag rejection, explicit private record persistence, and bounded single-pass discovery. These tests do not establish iOS or a-Shell runtime behavior.

The background tunnel reader waits cancellably at each TLS record boundary,
without expiring a healthy quiet connection during login, provisioning or local
signing. Its 120-second total record deadline starts only after the first byte
arrives and covers the remaining header and body without reset. Session teardown
cancels both idle and partial-record waits. Explicit handshake, CDTunnel setup
and service operations retain finite deadlines. No reconnect or retry is added.
This does not add a PiP helper or guarantee iOS foreground/background survival.
