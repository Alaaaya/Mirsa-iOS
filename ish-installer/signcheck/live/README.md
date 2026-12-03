# Mirsa iSH Wi-Fi update, download-only handoff

This branch artifact packages the unsigned Mirsa crash-fix CI input from run 47122150685. It is not a signed release. Downloading or checking it does not launch it. A separate explicit one-attempt approval is required before any execution. The previous Wi-Fi attempt is consumed. Do not rerun or reset it.

The future update uses the existing schema-2 pairing and authenticated device identity. It performs a read-only installation-proxy lookup before signing in and stops if any identity, team, extension, keychain or app-group data needed to preserve the installed app is missing or ambiguous. The bundle suffix is not proof of team; both installed entitlements and the chosen team must independently match. The app and extension keep their verified identities and use separate matching profiles. It never uninstalls the old app or changes app groups. After local signing and independent signature checks, it repeats the installed identity lookup before any staging upload.

Install errors carry bounded fixed diagnostic labels. Only known installation-proxy Error symbols are shown. Raw descriptions, installed metadata, file paths, credentials, tokens, profiles, signing keys and device identifiers do not appear in diagnostics. The uploaded scratch IPA uses a random isolated PublicStaging name. A placeholder icon or progress is not completion; the proxy must report Complete and the installed app must still match. A successful install is not a launch test.

Offline verification covers native transport and local signing with synthetic keys/profiles, including signing the exact pinned CI input. No account, device, profile or certificate operation was run for this build. The prior physical failure's cause has not been established.
