# Mirsa iSH Wi-Fi update, download-only handoff

This branch artifact packages the unsigned Mirsa crash-fix CI input from run 47122150685. It is not a signed release. Downloading or checking it does not launch it. A separate explicit one-attempt approval is required before any execution. The previous Wi-Fi attempt is consumed. Do not rerun or reset it.

The future update uses the existing schema-2 pairing and authenticated device identity. It performs a read-only installation-proxy lookup before signing in and stops if any identity, team, extension, keychain or app-group data needed to preserve the installed app is missing or ambiguous. The bundle suffix is not proof of team; both installed entitlements and the chosen team must independently match. The app and extension keep their verified identities and use separate matching profiles. It never uninstalls the old app or changes app groups. After local signing and independent signature checks, it repeats the installed identity lookup before any staging upload.

Install errors carry bounded fixed diagnostic labels. Only known installation-proxy Error symbols are shown. Raw descriptions, installed metadata, file paths, credentials, tokens, profiles, signing keys and device identifiers do not appear in diagnostics. The uploaded scratch IPA uses a random isolated PublicStaging name. A placeholder icon or progress is not completion; the proxy must report Complete and the installed app must still match. A successful install is not a launch test.

Offline verification covers native transport and local signing with synthetic keys/profiles, including signing the exact pinned CI input. No account, device, profile or certificate operation was run for this build. The prior physical failure's cause has not been established.

Startup metadata failures now identify whether the native device connection/lookup failed, the private snapshot could not be parsed, or installed main/extension identity validation rejected a missing or incompatible field. Metadata rejection reports only a fixed reason label, never field values. All identity and data-preservation requirements remain mandatory; this change does not invent missing metadata or make an incompatible update installable.

The prior generic startup error was reproduced from the exact shipped payload with a successful synthetic helper response missing installed entitlements. That demonstrates a diagnostic gap, not the physical reason for wifi13. Turning LocalDevVPN on during the attempt is not enough to establish a transport cause. Offline cases cover one helper that succeeds after simulated late VPN availability, a failed lookup/transport, an empty app catalog, and incomplete metadata. There is no connection or account retry. If the native final read-only completion line is printed, its scoped lookup and private snapshot write have completed; device model/version lines alone do not prove that.

Code order places snapshot parsing and the mandatory update gate before the public anisette catalog, attestation setup, credential form and Apple account submission. A failure at that gate cannot submit account credentials. This does not mean zero network activity, since the shell can fetch public packages and the GitHub payload before the local helper runs. The physical wifi13 metadata was not captured, so neither the exact missing field nor a general no-contact claim is inferred from stage=startup alone.


Offline team diagnostics preserve every identity gate and comparison order.
A team mismatch reports its fixed field source, expected team, and both team
field descriptors. Only exactly ten ASCII alphanumeric characters may appear
as an actual team value. Other strings are fully redacted with a capped length;
missing, null and wrong types are distinct. No arbitrary strings, raw metadata,
entitlements, container paths, device IDs or credentials are printed.
An absent optional TeamIdentifier still remains optional. A matching Apple ID
does not establish the actual installed team. No account or device attempt
is authorized by downloading this diagnostic build.
