Standalone iSH signing and installation test, isolated from existing Mirsa.

The launcher uses the existing local pairing record and a separate build whose install command only accepts com.alaa.mirsa.signcheck.TEAM (10 alphanumeric uppercase team characters). Both Python and Rust check the IPA's real bundle identifier before upload. All old read-only commands remain read-only in the default Rust build.

The tiny own arm64 app is compiled from main.c with clang and LLVM ld64.lld, against a link-only libSystem stub. It returns immediately and contains no UI, account data or access to Mirsa containers. Not device-tested. The unsigned archive cannot install before local real signing.

The local flow checks device identity, obtains explicit anisette consent, then allows one Apple SRP sign-in attempt, plus necessary successful 2FA continuation. Any auth failure stops. There is a persistent attempted marker. No hidden retry, certificate revocation or app deletion. Unsupported SMS verification stops instead of making extra requests.

A private local session and signing key remain under ~/.mirsa/signcheck for a later separately implemented real Mirsa handoff. They are private files, not Keychain and not encrypted against device backups. No credential or token goes in the test app. Do not send these files or pairing.plist to anyone. The final real-app handoff/ACK/Keychain flow is not implemented by this standalone test.

Validation performed without Apple authentication or a connected device: 25 install-build Rust tests, 37 default read-only Rust tests, 36 pinned signer tests, 10 flow tests, and synthetic cryptographic signing/self-verification of the actual cross-compiled executable. Real Apple signing and device acceptance require the owner's on-device execution. Neither is claimed as already successful.

HTTP prelogin fix, Dec3. Reproduced unauthenticated GET of servers.sidestore.io/servers.json returning 403 with Python-urllib/3.12 and 200 with the explicit Mirsa-iSH-signcheck/0.2 User-Agent. The public catalog request now sets this descriptive default User-Agent. Explicit Apple client headers remain unchanged. There is no retry, fallback server, TLS relaxation, account-auth request, or provisioning request in this public reproduction. The first listed provider's public /v3/client_info GET also returned 200.

Errors now report a fixed stage identifier, HTTP status when available, and sanitized original-request host/path. Query, fragment, userinfo, arbitrary paths, response bodies, headers, passwords and tokens are never reflected. Wrapped transport errors retain their sanitized origin. Apple public service lookup and device-attestation provisioning are separate from Apple account authentication, which still starts only after both credential prompts, explicit local approval, and the persistent one-attempt marker. The marker is never cleared or reset by the launcher.

Offline regression tests include every diagnostic stage, wrapped HTTP 429 without retry, catalog failure before credentials with no attempt marker, existing-marker refusal, Apple User-Agent preservation, redaction and bundle protection. No physical-device network trace was available, so the reproduced catalog failure is not claimed as a captured device request.
