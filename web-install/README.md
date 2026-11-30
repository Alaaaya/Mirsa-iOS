Mirsa on-device installation staging

This is a PREPARATION prototype, not a completed installer. The site and shell script collect no Apple Account data. Public release preparation is implemented and tested. Installation and refresh deliberately stop with status78 before any account or network work. No SideInstaller builds or sources are distributed.

Run tests with python3 web-install/test_installer.py and node web-install/test_page.js. Run shell syntax with sh -n web-install/install.sh.

The website uses only local assets, no trackers or external fonts, and no credential forms. Deploy only the five curated public files index.html, style.css, app.js, install.sh, mirsa-icon.png behind HTTPS. Never serve the full repository, research, logs, session storage or private pairing records.

Preparation discovers GitHub's latest stable Alaaaya/Mirsa-iOS release, requires its official SHA256 digest, restricts the source path, validates the Mirsa bundle and checks archive integrity. Public release2.9.6 was actually verified during development. This is not proof of signing or device installation.

Credentials must only ever be entered into the actual on-device signing engine, and that engine must authenticate directly to Apple, never to Mirsa. No password in command arguments, shell history, environment, URLs, website fields, telemetry, logs or saved configuration. Pairing records and session tokens are secrets too. Any future local web UI must bind only to loopback with an unguessable route, origin and Host checks, CSRF protection, and no permissive CORS.

Current SideInstaller license is NOT the old GPL assumption. It is custom and forbids official-build redistribution and commercial uses without written permission. siboot's own MIT package metadata does not override the license of the SideInstaller source it includes. This wrapper neither downloads nor executes siboot. Conceptual research credited to SideInstaller by FrizzleM at https://github.com/FrizzleM/SideInstaller and https://github.com/FrizzleM/siboot. Investigated independent MIT libraries are https://github.com/nab138/isideload and https://github.com/jkcoxson/idevice.

Integration must remain disabled until an independently licensed ARM64 musl engine is built, dependencies audited, no secret logging verified, real iPhone pairing/sign/install exercised, and the exact post-sign provisioning expiry recorded. A successful download is not a successful installation. Reinstall with the same Apple developer team without deleting the existing app; certificate revocation or team/bundle changes must not be silent.

No silent or guaranteed iOS background renewal is currently claimed. A daily personal automation is only useful with documented Open Minis execution support and realistic foreground/unlocked and LocalDevVPN requirements. No artificial media or other keepalive techniques. The own-profile expiry banner patch uses actual ExpirationDate and less-than-48-hour policy, not first-launch-plus-seven-days. An in-app banner cannot execute after iOS refuses to launch an expired app.
