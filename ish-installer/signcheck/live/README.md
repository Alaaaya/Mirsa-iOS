Dec3 push acceptance correction and plain terminal Arabic. This supersedes the earlier XMLUI-alert rejection note. Alaa reports that the trusted-device code actually ARRIVED after launcher fe7f3f92 had aborted with HTTP200 at twofactor-request. Thus the push endpoint works on the physical phone and our post-response abort was wrong. The exact response bytes were not captured and are intentionally not logged, so the particular XMLUI/body predicate hit on-device is not proven. Offline fixtures prove that the previous code falsely rejected opaque successful XMLUI alert/error/invalid-XML bodies and non-200 2xx. The push GET now treats every 200..299 as transport acceptance for empty/opaque/XMLUI/plist-without-ec responses. It does not parse XMLUI as account errors or require a validation response. Transport acceptance is not independent notification-delivery proof. Structured numeric Apple account/session errors are still honored; code verification still requires the real successful validateCode response. Bag-resolved URL, request method, headers and trust checks are unchanged. No speculative endpoint/header change.

A transient failed push request now preserves the code field and an explicit SMS action in the SAME account challenge and process. It never automatically re-sends push/SMS or starts a new login. A manually entered existing code can be validated without another push. HTTP401/403, explicit numeric account rejection, TLS certificate/trust failures, malformed/security boundary violations and wrong verification codes remain fatal. No new grant, marker reset, account request, anisette provisioning, device call or installation was performed in development. Consumed wifi-03 remains consumed; this publication is DOWNLOAD ONLY and is not authorization to run.

Plain progress output no longer mixes Arabic labels with Latin device names, software names, numbers or URLs on the same line. It wraps logical words using wcwidth display cells, then shapes/reorders each Arabic line exactly once with the existing bundled reshaper/bidi. The existing TUI retains its own renderer and receives no pre-shaped text. Width is re-read for each progress message and one cell is reserved to prevent terminal autowrap. At very narrow widths an individual overlong word/value is elided with an ellipsis instead of being split midword. Values are not changed in protocol/storage. ANSI and directional control injection are stripped from displayed values. Only fixed native success messages and known device-label values are forwarded through this renderer; native stderr, unknown lines and errors are not echoed. The native helper protocol/binary remains unchanged; its bounded success messages are displayed after that local helper completes. The bootstrap uses short Latin-only messages before the renderer is available. No account/password/code/token output is added.

Offline regressions cover every 2xx status and empty/plist/XMLUI body shapes, structured numeric errors, non2xx, same-challenge manual-code and explicit SMS navigation after transient push failure, cancellation/wrong-code/no-resend/security boundaries, terminal widths including extreme narrow displays, native progress/log filtering, resize, Unicode display-cell widths and real Linux PTY progress rendering. Actual iSH rendering of this new build is still untested. Existing one-attempt, Wi-Fi schema2 and standalone-app isolation tests remain mandatory.

Previous history follows.

Wi-Fi schema2 integration, Dec3 2026. This revision only supports Wi-Fi with LocalDevVPN for the standalone test-app flow. It requires an existing schema2 pairing record containing the saved iPhone public key and identity before discovery or any TCP connection. A legacy record stops with an explicit secure re-pair instruction, never an automatic replacement. Physical Wi-Fi pairing worked with the earlier secure diagnostic; this newly integrated build has not been device-tested. No Apple account, provisioning, connected-device or installation requests were made during its development. No consumed-attempt marker was reset. Downloading is not approval for another sign-in attempt.

The embedded install-capable i386 Rust build is now 0.3.3. Signcheck uses only the authenticated mDNS-discovered dynamic port on 10.7.0.1, checks the pinned Ed25519 PairVerify signature, and compares RSD identity before the Python flow can proceed. There are no signcheck cellular/loopback TCP fallbacks, fixed service probes, port scans or trust downgrades. Existing explicit pairing and diagnostic commands remain separate, unchanged unless noted by their own history. The original pairing file is preserved.

The Apple ID/password and 2FA prompts now use the same Arabic-primary purple terminal shell, built from bundled prompt_toolkit 3.0.53 and wcwidth 0.2.13, with their licenses and wheel hashes in vendor-pins.json. Account input stays LTR; password/code redraws are masked. Tab/Shift+Tab and up/down move focus, left/right edit, Enter advances then explicitly activates the button, Esc goes back or cancels at the first field, and Ctrl+C cancels. Empty 2FA input retains its original explicit one-push/SMS meaning, but only after activating Continue. Terminal mouse reporting is off, so tap-to-focus is not claimed. Narrow terminals scroll around focus and resize is supported. Arabic shaping/visual rendering depends on the terminal, and iSH-device appearance has not been verified. No plaintext password/code is logged, copied to the internal clipboard, or saved to history.

These are presentation changes only. The one-attempt marker and all code from marker creation through Apple authentication, required 2FA continuation, developer provisioning, signing, installation and cleanup are byte-identical to the previous archive. Existing explicit push/SMS choices, masked server-provided phone IDs and no-retry boundaries are retained. Cancellation before submitting Sign In does not create an account or consume the attempt. A cancellation during 2FA keeps the attempt consumed, as before.

Offline checks for this revision include 46 install-build Rust tests natively and under qemu-i386, 58 default read-only Rust tests in both environments, 18 vendor crypto tests in both environments, i386 release compilation, and 152 Python/signer/terminal tests on source and extracted archive with socket/DNS operations blocked. Terminal tests cover focus, editing, masking, explicit submission, cancellation, narrow resize, real Linux PTY raw-mode/cursor/alternate-screen restoration on success, Ctrl+C and exceptions. Offline tests are not proof of real Apple signing, SMS delivery or physical installation.

Previous revision history follows.

Standalone iSH signing and installation test, isolated from existing Mirsa.

The launcher uses the existing local pairing record and a separate build whose install command only accepts com.alaa.mirsa.signcheck.TEAM (10 alphanumeric uppercase team characters). Both Python and Rust check the IPA's real bundle identifier before upload. All old read-only commands remain read-only in the default Rust build.

The tiny own arm64 app is compiled from main.c with clang and LLVM ld64.lld, against a link-only libSystem stub. It returns immediately and contains no UI, account data or access to Mirsa containers. Not device-tested. The unsigned archive cannot install before local real signing.

The local flow checks device identity, obtains explicit anisette consent, then allows one Apple SRP sign-in attempt, plus necessary successful 2FA continuation. Any auth failure stops. There is a persistent attempted marker. No hidden retry, certificate revocation or app deletion. SMS is available only by explicit local choice; trusted phone IDs come only from Apple and no request is retried.

A private local session and signing key remain under ~/.mirsa/signcheck for a later separately implemented real Mirsa handoff. They are private files, not Keychain and not encrypted against device backups. No credential or token goes in the test app. Do not send these files or pairing.plist to anyone. The final real-app handoff/ACK/Keychain flow is not implemented by this standalone test.

Validation performed without Apple authentication or a connected device: 25 install-build Rust tests, 37 default read-only Rust tests, 36 pinned signer tests, 10 flow tests, and synthetic cryptographic signing/self-verification of the actual cross-compiled executable. Real Apple signing and device acceptance require the owner's on-device execution. Neither is claimed as already successful.

HTTP prelogin fix, Dec3. Reproduced unauthenticated GET of servers.sidestore.io/servers.json returning 403 with Python-urllib/3.12 and 200 with the explicit Mirsa-iSH-signcheck/0.2 User-Agent. The public catalog request now sets this descriptive default User-Agent. Explicit Apple client headers remain unchanged. There is no retry, fallback server, TLS relaxation, account-auth request, or provisioning request in this public reproduction. The first listed provider's public /v3/client_info GET also returned 200.

Errors now report a fixed stage identifier, HTTP status when available, and sanitized original-request host/path. Query, fragment, userinfo, arbitrary paths, response bodies, headers, passwords and tokens are never reflected. Wrapped transport errors retain their sanitized origin. Apple public service lookup and device-attestation provisioning are separate from Apple account authentication, which still starts only after both credential prompts, explicit local approval, and the persistent one-attempt marker. The marker is never cleared or reset by the launcher.

Offline regression tests include every diagnostic stage, wrapped HTTP 429 without retry, catalog failure before credentials with no attempt marker, existing-marker refusal, Apple User-Agent preservation, redaction and bundle protection. No physical-device network trace was available, so the reproduced catalog failure is not claimed as a captured device request.

Apple lookup TLS fix, Dec3. The exact original unauthenticated GET with the public provider client metadata failed on Linux before HTTP with SSLCertVerificationError, verify code 19 (self-signed certificate in chain). The presented chain ends at Apple Root CA, absent from the Linux trust store. Downloaded the official root over normally verified HTTPS from https://www.apple.com/appleca/AppleIncRootCertificate.cer and checked its DER SHA256 against Apple's published root-store listing (https://support.apple.com/en-us/126047): b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024. The same original GET with only this trust correction returned HTTP 200 and a plist containing 149 service URLs. No HTTP status existed for the original TLS failure. No headers or method needed changing, no certificate verification or hostname checks were disabled. Device failure was not network-captured, so this is a reproduced matching public lookup failure, not a captured iSH trace.

The pinned PEM is included in vendor-pins.json and loaded only for gsa.apple.com in a default verified TLS context, never into the system/global trust store or external anisette requests. Transport diagnostics now safely classify certificate verification (numeric verify code), TLS handshake, DNS, timeout, connection and other URL transport errors. They say HTTP=unavailable when TLS/transport failed before a response and retain real HTTP status through nested wrappers, including unannotated HTTPError. No exception messages or TLS text are printed. Both consent gates now explain Enter to acknowledge and Ctrl+C to cancel, retaining the external-service disclosure and single-attempt Apple-account/install notice. The persistent attempt marker, no-retry policy and protected bundle guards remain unchanged.

Anisette provisioning fix, Dec3. The launcher no longer takes the first catalog entry indiscriminately: it selects the first native Mac backend (catalog kind 2), displays that exact URL, and requires Enter consent before contacting it. If no native Mac backend is listed it stops. There is no automatic rotation, retry, fallback, account-marker reset or TLS bypass. Provider state is namespaced by SHA256 of the normalized selected URL, so an adi.pb from another backend is not reused or deleted.

The original selected Android backend ani.sidestore.io was unavailable with HTTP 502 at client_info during bounded Linux diagnostics, so the device's finishMachineProvisioning HTTP 401 was NOT independently reproduced on that backend and no claim is made to have captured its body. Published SideStore reports identify this exact finish/PTM-TK 401 and Android ADI environment mismatch; native Mac providers succeed. Sources https://github.com/SideStore/SideStore/issues/1745 and https://github.com/murk-sus/SayoSign-Desktop (provider diagnostics are reports, not an Apple guarantee). The standard handshake itself was already ordered correctly. The backend incompatibility is the evidence-supported diagnosis, not a proven capture of this device's exact failure.

Account-free Linux reproduction against catalog-selected https://new.ani.sidestore.io succeeded BEFORE and AFTER the patch: URL bag HTTP 200, startMachineProvisioning HTTP 200, finishMachineProvisioning HTTP 200, then ProvisioningSuccess and fresh v3 headers. Only bounded isolated in-memory identities were used, without an account name, password, SRP request, developer request or connected-device operation. No server diagnostic state was saved. This proves the replacement backend completes attestation; it does not prove Apple account login or iPhone installation.

The local patch also fixes a definite identity omission: native v3 get_headers returns MD/MD-M/RINFO, not our device UUID and MD-LU. These are now supplied locally from the same 16-byte identifier used at provisioning (lowercase UUID and SHA256 hexadecimal respectively), ignoring remote identity overrides. Provisioning includes fresh UTC time, timezone and locale. The provider's own client_info and user_agent remain the GrandSlam metadata without invented overrides. Reference implementation https://github.com/SideStore/apple-private-apis/blob/master/omnisette/src/remote_anisette_v3.rs and server behavior https://github.com/SideStore/omnisette-server/blob/main/src/provider_instance.rs. A phase guard rejects duplicate or reordered websocket commands before making additional Apple requests; attestation persists only after final successful adi_pb decoding.

Offline validation now runs 69 tests including the full synthetic websocket transcript, message/body ordering, identical local identity across Apple start/finish and returned headers, malicious/shared remote identity rejection, out-of-order and duplicate message rejection, finish HTTP401 propagation without retry/state persistence, native Mac selection/no Android fallback, reused successful state, Enter/Ctrl+C consent, one-login marker and protected apps. Existing Rust executable and unsigned test IPA are unchanged. Test command PYTHONPATH=vendor python3 -m unittest test_run test_http test_anisette vendor.tests.test_sign.

Offline account-authentication diagnosis, Dec3. No Apple authentication, provisioning, developer service or connected-device request was performed for this revision. Public source/package downloads only. The existing consumed-attempt marker remains untouched. Publication is not permission to sign in again. A future attempt requires the owner's new explicit approval and a separately reviewed authorization mechanism; this launcher does not reset or bypass the marker.

A definite clean-install defect was reproduced before any transport call. The previous payload and apk requirements omitted srp and six, while AppleAccount.login_inner imports srp lazily as its first step. On a clean environment this raises ModuleNotFoundError before SRP init and the old diagnostic prints only stage=apple-account-auth. The device's installed Python modules were not inspected, so this matching reproduction is not proof of its exact failure. Upstream srp 1.0.22 pure-Python sources and six 1.17.0 are now bundled unmodified with licenses and exact SHA256 provenance. An import preflight runs before device access, provider traffic, credential prompts or attempt consumption. Isolated python3 -I -S confirms the SRP backend and six resolve entirely inside vendor without site packages.

The previous error_summary never printed arbitrary exception text, which protected secrets but hid missing imports, invalid SRP fields and all BoundaryError messages. GrandSlam.check_response discarded Response.Status.ec and em when raising a generic BoundaryError. The revised flow reports fixed stage/substage names, real HTTP status when available, bounded numeric Apple ec and only em=[redacted] or em=[absent]. Arbitrary upstream em, account names, passwords, response bodies, headers, proofs and tokens are never reflected. Successful HTTP responses carry status to later plist/status failures. HTTP error bodies are parsed locally with a 65536-byte cap to recover nested plist status or JSON 2FA serviceErrors, retaining exception causes and never retrying. Malformed or absent status is rejected instead of assuming ec=0.

The password transform matches SideStore SideSign Authentication.swift and the published BellLabs implementation. s2k derives PBKDF2-HMAC-SHA256 from the raw SHA256 UTF-8 password digest. s2k_fo uses its lowercase ASCII hexadecimal representation. Both output 32 bytes. Four frozen deterministic vectors generated with the independently authored Cypheriel SRP implementation, not the production pysrp library, compare RFC5054 N2048/g2, k, x, u, A, S, K, M1 and M2. They cover both password protocols, Unicode password input, and deliberately short A/B to distinguish padded k/u/g from minimal proof encodings. PBKDF2 fixture values were generated with an independent iterative HMAC loop rather than hashlib.pbkdf2_hmac. All values match the shipped implementation. Fixture provenance includes exact source revision and SHA256. No evidence of a password-key or SRP arithmetic defect was found, so those transforms were not changed.

Public comparisons used https://github.com/SideStore/SideSign/blob/main/Sources/DeveloperPortal/Authentication.swift and https://gist.github.com/Cypheriel/c661305277d45c9d9c2e7ee5fc8a8059 at revision e6d3dea07110570dc4e9a2fe98d402c2b32215e5 and https://gist.github.com/BellLabs/b9dc6373f943085b2a0a77cdb11d7002. The current init and complete plist field names match SideSign. SideSign lowercases the account name, uses Boolean CPD flags and includes more identity/time CPD fields, whereas this older isideload-derived path uses string flags and fewer CPD fields. Header casing is immaterial. These compatibility differences were recorded but not speculatively changed because no device error response supports them as the cause. The already-correct provider UUID, LU, time and server identity behavior remains unchanged.

Offline validation passes 88 tests with socket connections and DNS disabled. Nineteen new tests exercise the real production SRP module against independent vectors, init and complete synthetic error responses -20209/-22406, trusted-device 2FA nested status, HTTP errors and successful HTTP status propagation, missing/invalid protocol fields, redaction including structured/malicious em, dependency preflight before prompts/markers/device access, and pin consistency. Existing no-retry, marker-preservation, signing and protected-bundle tests remain green. The test-install executable and unsigned test IPA are byte-identical to the previous release. Apple account authentication, real signing and physical installation remain unverified.

Upstream dependency archives are pinned by SHA256. srp 1.0.22 source is f330d0ec7387e2ac8577487b164963155d4a031bca6e2024f1b0930eb92baa5d. six 1.17.0 wheel is 4721f391ed90541fddacab5acf947aa0d3dc7d27b2e1e8eda2be8970586c3274. Both dependency licenses are distributed. Only the pure Python SRP backend is enabled; no ctypes or optional compiled crypto backend is shipped.

Offline SPD parsing correction, Dec3. The exact d7081e47 shipped flow enters spd-decrypt only after a successful complete response, a constant-time M2 match, verify_session, and a non-None session K. Therefore the reported device stage demonstrates a verified SRP password proof, not a finished 2FA login or usable app-token session. self.spd is assigned only after decoding; session-for-mirsa.plist is written much later after app-token, provisioning and local signing. This failure cannot reach either write. Apple may have created transient server-side authentication state; we cannot infer its retention, completed login, or absence from the local stage alone. No live account, provisioning, certificate or device requests were made for this fix. The consumed attempt marker remains unchanged and a new attempt still needs separate explicit approval.

A definite parser defect was independently reproduced with OpenSSL-generated AES-256-CBC ciphertext and synthetic K. The existing HMAC-SHA256(K, "extra data key:") and HMAC-SHA256(K, "extra data iv:")[:16], PKCS7, and verified K match SideSign and BellLabs exactly and were not changed. A valid decrypted XML dict lacking its declaration causes plistlib.loads with automatic sniffing to raise InvalidFileException. Explicit FMT_XML parses it. BellLabs revision 595e787c0e22150aadaa1ce75fcb0ad0a592c10b uses exactly that explicit XML format; JJTech0130/grandslam adds the declaration for the same issue. Binary plist including UID is preserved; bounded JSON dictionaries are also accepted as in SideSign. No speculative changes to passwords, SRP, CPD or sessions were made. Device plaintext was deliberately not captured, so this matching proven defect is not proof of the exact device exception.

Decoding now separates fixed safe substages for input validation, key derivation, AES-CBC, padding, parsing and dictionary type. Diagnostics print only allowlisted failure reasons and exception class names, never exception text, plaintext, ciphertext, proofs, K, account names or tokens. Ciphertext and therefore plaintext remain bounded to 1 MiB. JSON rejects non-finite numbers; XML entity declarations and malformed input fail closed. No retry is introduced. test_spd_reference_vectors.json records 12 frozen synthetic vectors generated with OpenSSL CLI HMAC and AES rather than production cryptography or Python hmac. It pins BellLabs and SideSign source URLs and SHA256. Source and packaged suites pass 101 tests with socket connections and DNS blocked, including original parser rejection, corrected headerless XML, full XML/binary/UID/JSON, invalid input/padding/format/type, M2 gate, verified K forwarding, and a real offline SRP-to-SPD failure that preserves the consumed marker, never requests an app token, and writes no session file. The install executable and unsigned IPA remain byte-identical. Physical device signing and installation remain unverified.

Offline trusted-device delivery correction, Dec3. No Apple account, provisioning, 2FA, certificate or connected-device request was performed. The owner's running f1d740f8 session is not modified or restarted, its attempt marker remains consumed, and this revision grants no new login permission. A replacement launcher cannot patch a running process or recover its in-memory SPD. The launcher still never clears the persistent marker.

The old login_once accepts needs_device_2fa_verification without any way to request a missing notification. login_inner returns that state for trustedDeviceSecondaryAuth plus hsc409, with a categorical "already sent" message. A synthetic production-SRP fixture reproduces this skipped-trigger path. It is not a captured trace of the owner's live response, and 409 can represent an already active push challenge rather than definite omission by Apple. SideSign also treats pushedCode/409 as possibly already sent. Therefore the patch does NOT blindly resend on 409. It offers a hidden local prompt to enter an existing six-digit code, or press Enter to request exactly ONE trusted-device notification as a continuation of the same transaction. After that explicit request it prompts for the code once. Empty/invalid code, request error, 429, rejection or failed completion stops. No resend loop, SMS fallback, anisette resync, extra login attempt, marker reset or retry is introduced. Initial needs_device_2fa still requests just once, as before.

A separate definite header omission was found. send_trusted_device_2fa uses raw_get, which does not merge base_headers like plist_request does. Its request therefore lacked the selected provider's User-Agent, X-Mme-Client-Info, app/version and Accept/Content-Type headers. The shared 2FA builder now merges the existing base metadata with fresh anisette headers and Accept-Language en-us. The identity token was already correct and remains base64(UTF8(adsid + ":" + GsIdmsToken)). The trigger remains one GET to the HTTPS Apple-only bag URL trustedDeviceSecondaryAuth, no hardcoded endpoint or TLS bypass. No header, identity token, code, account or response body is logged. Existing validation transport/method is deliberately unchanged in this narrowly scoped trigger revision.

Source comparisons were read from immutable public GitHub sources. SideSign https://raw.githubusercontent.com/SideStore/SideSign/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/DeveloperPortal/Authentication.swift SHA256 590f1af0b5e6393a7cd51d6e5c02a94e8f3d22b3ff82e2a463a13912a3f166f4 uses an explicit trusted-device request, GET, complete client/anisette headers, and base64 dsid:idmsToken. Its pushed-code path can start directly with code entry and permits an explicit request from the UI. JJTech https://raw.githubusercontent.com/JJTech0130/grandslam/135df2ede1055d9d93452991819a704a9b723c07/src/grandslam/gsa.py SHA256 18d889a1eef8631e152ba1bb7ec42c3c24d5d4b9a6c19885f978af17e988d235 triggers the notification using GET with client headers and the same encoded identity. Its disabled TLS verification was NOT copied. The documentation catalog had no Apple GrandSlam entry; these source references are the available protocol evidence.

The Arabic prompt supports a manually obtained trusted-device code if that device exposes such an option. It does not claim every iOS version has a Get Verification Code control and never asks the owner to disclose the code outside local iSH. Eleven new offline regressions cover the actual 409 state path, explicit single delivery, existing code without resend, blank/invalid input, failed trigger, wrong verification, exact encoded identity and headers, bag host protection, no session and redaction. The complete source and extracted-package suites each pass 112 tests with socket connections and DNS forbidden. Existing marker and no-auth-retry tests remain green. Python compileall, shell syntax and all vendor pins pass. Test-install executable and unsigned IPA remain byte-identical. Real notification delivery and physical signing/installation are not claimed verified.


Explicit SMS fallback update, December 3

This section supersedes the earlier no-SMS limitation and the old trusted-device POST validation description. The default Enter choice explicitly requests one trusted-device push, including a 409 active-challenge state. An existing six-digit trusted-device code can be entered directly or through option 1 without sending anything. Option 2 selects SMS instead, or switches to SMS from the one post-push code prompt. Option 0 or Ctrl+C cancels. No path opens another app. The Arabic terminal says «لا تطلع من iSH، الرمز بيطلع كإشعار فوق» and immediately explains that banners depend on notification settings. It never sends the owner to Settings or Safari.

SMS selection first makes a JSON GET to https://gsa.apple.com/auth and validates the actual returned trusted phone identifiers. Only masked final-two-digit labels are displayed or returned to the UI. One returned number still requires confirmation with Enter. Multiple numbers require an explicit numbered selection; there is no guessed ID or default selection. Confirmation issues exactly one PUT to https://gsa.apple.com/auth/verify/phone with phoneNumber.id and mode sms. The hidden code is verified once by POST to https://gsa.apple.com/auth/verify/phone/securitycode with the same phoneNumber.id, mode sms, and securityCode.code. All three requests have coherent JSON, anisette, client metadata and base64 identity headers. No credential, account token or verification code goes to the anisette service.

Trusted-device notification and code validation both use Apple bag-resolved HTTPS GET endpoints. Validation uses the security-code header and a top-level ec/em plist, not a GSA POST envelope. Application-level errors are rejected even on HTTP 200. SMS HTTP 412 is accepted only for a matching, unlocked hsa2 SMS challenge for the selected phone. Active-code errors -22979 and -22981 are recognized only on HTTP 400, 409 or 412. HTTP 401, HTTP 429, invalid codes and all other failures stop without automatic SMS fallback, resend or login retry. The only second SRP round is the required continuation after successful mandatory verification. The persistent consumed-attempt marker is never removed or reset.

Reference protocol is pinned to nab138/isideload commit 326e56229d0727cb6e7b34c8cf03e37e2cd3e17d, files isideload/src/auth/apple_account.rs and isideload/src/auth/grandslam.rs. Immutable raw source URLs and SHA256 hashes are recorded in vendor-pins.json. AltSign pull request 62 provides additional public confirmation of the JSON SMS endpoint correction. Its unrelated retries and guessed phone-ID fallback are not used here.

Source and extracted-package suites pass 138 offline tests with socket connections and DNS blocked. Fixtures assert exact request methods, URLs, bodies and identity headers, actual urllib PUT construction, trusted-device GET validation, masked server-only phone selection, active-challenge handling, error redaction, no account material to the external anisette service, cancellation at every prompt, consumed-marker preservation across actual main-flow cancellation and reentry, cross-path push-to-SMS continuation, and no retry after auth, throttling or wrong-code failures. Python compileall, shell syntax and vendor pins pass. The test-install executable and unsigned test IPA are unchanged. No Apple account authentication, provisioning, SMS, push, certificate or device request was made for this update. Real notification/SMS delivery and physical signing or installation are not verified. Downloading the new launcher is not consent for a new account attempt, and it must not be executed until the owner separately approves and the consumed-attempt policy is handled by the parent owner.


Python compatibility correction, December 3

prompt_toolkit 3.0.53 requires Python 3.10 and its evaluated Filter | bool alias crashes during import on the stable iSH Alpine 3.14 Python 3.9 runtime. This happens before the account prompt or any Apple authentication. The package now vendors upstream prompt_toolkit 3.0.52, the last release advertising Python >=3.8, without modifying its source. wcwidth stays at 0.2.13. The complete standalone application supports Python 3.9 and newer. Older Python exits with a short Arabic explanation before importing any dependency. No repository change, Alpine upgrade, account protocol, credential handling, retry, schema2 trust check, binary, or test IPA changes are included.

Distribution evidence is the official Alpine 3.14 release note stating Python was upgraded to 3.9 and the iSH default-filesystem issue 2733. The exact Python patch version on the owner's phone remains unknown. A real separate Alpine 3.14.10 x86 rootfs was installed in the build sandbox with its official Python 3.9.17-r0 and py3-cryptography 3.3.2-r1 packages. All source tests and full production import smoke tests run under that actual interpreter, not a patched version check or compile-only emulation. A separate CPython 3.9.25 environment and host Python 3.12 also run the offline suites.

Actual old-runtime testing additionally exposed Python 3.9 HTTPError's closed-tempfile attribute delegation in diagnostics. Access to our own exception metadata now uses the exception dictionary rather than triggering that forwarding hook. A regression exercises closed HTTP errors through both diagnostic contexts and checks HTTP status plus redaction. No network/request behavior changes. An old-cryptography issuer-name reference assertion now uses its portable no-argument public_bytes call. The production signer already has a tested DER fallback and is unchanged. Real PTY restoration asserts every mode/speed flag and every named control character; it excludes the uninitialized tail of musl NCCS beyond actual Linux c_cc controls, which Python 3.9 exposes as nondeterministic padding. Password masking, focus navigation, cancellation, resize, alternate screen, cursor restoration, and raw-mode cleanup remain tested.

The smoke test imports run.py before any runtime main call, all mirsa_ashell, srp and wcwidth modules, and all nonoptional POSIX prompt_toolkit modules under a blocked network audit hook. Windows-only and optional contrib/pyperclip adapters are outside the shipped application's runtime dependency graph. No account, provisioning, connected-device request, physical install, or attempt-marker reset is performed. Physical iSH execution of this new package remains for the owner.

Selectable Arabic verification update, December 3

This section supersedes all earlier numeric-menu and guaranteed-banner wording. The verification screen now has large focusable Arabic buttons «ابعتلي إشعار», «ابعتلي SMS», «عندي رمز». Tab, Shift+Tab and arrows select a button, Enter activates it. No menu codes are shown or typed. SMS-only challenges omit the inapplicable push button. Trusted phone choices are individually selectable masked-tail buttons; identifiers still come only from the authenticated Apple response. The separate three-row six-digit field masks every redraw, requires exactly six ASCII digits, and offers an explicit SMS button after a push. Passwords and code bytes remain LTR and are never reshaped. Arabic labels are shaped and visually ordered using upstream arabic-reshaper 3.0.0 and the pure-Python python-bidi 0.4.2, with MIT and LGPLv3 licenses bundled respectively. These upstream Python dependencies are unmodified. Physical iSH appearance and touch input remain unverified; mouse reporting is intentionally off.

The message «تم الطلب، استنى الإشعار…» is shown only after the explicit single push request returns an accepted state. It does not claim delivery. A proven local acceptance defect is fixed: an HTTP-success response containing an XMLUI alert or a JSON/plist application error was previously treated as a successful request. Now the push path requires HTTP 200 and rejects bounded XMLUI error alerts (preserving SideSign pinView and identified-alert UI exceptions), malformed XML, entity declarations, oversized bodies and numeric application errors without reflecting response text. The original HTTPS Apple-only bag endpoint, GET method, base64 dsid:idmsToken identity, coherent provider metadata and fresh anisette headers are unchanged. There is still no automatic resend, SMS fallback, account retry, marker reset or extra SRP round except the single successful-2FA continuation. Tests reproduce the old false-positive acceptance with synthetic HTTP 200 error bodies; no trace of the owner's actual response exists, so this defect is not claimed to explain that phone's missing notification.

Public source comparison read SideSign Authentication.swift at https://github.com/SideStore/SideSign/blob/main/Sources/DeveloperPortal/Authentication.swift and AltSign ALTAppleAPI+Authentication.m at https://github.com/rileytestut/AltSign/blob/master/AltSign/Apple%20API/ALTAppleAPI%2BAuthentication.m. Both use GET https://gsa.apple.com/auth/verify/trusteddevice and GET validation with the security-code header. AltSign uses text/x-xml-plist media headers as this client already does. SideSign uses application/x-buddyml Accept and application/x-plist Content-Type and validates HTTP 200 plus XMLUI error alerts. Media-type differences alone do not establish a delivery defect and were not speculatively changed. SMS JSON PUT/POST endpoints agree with merged AltSign PR62 https://github.com/rileytestut/AltSign/pull/62. Reports at https://github.com/altstoreio/AltStore/issues/1844 describe missing pushes in other clients too, but do not diagnose this device. No account or Apple endpoint was called during this audit.

iSH survival guidance is now to remain in the foreground and keep the screen awake during the in-memory 2FA session. A restarted shell cannot recover the lost in-memory account transaction and remains blocked by its consumed-attempt marker. The public iSH background wiki https://github.com/ish-app/ish/wiki/Running-in-background documents the optional location-backed /dev/location background mode, but it requires location access and is not enabled, installed or suggested as a guarantee here. Maintainer discussions https://github.com/ish-app/ish/issues/1516 describe expected iOS suspension, and https://github.com/ish-app/ish/issues/1444 state memory limits and Jetsam still apply. No busy loop, hidden service, secret/session checkpoint or location permission is introduced. A keyboard interaction is not proven to cause the observed restart; without the phone's crash/Jetsam logs its exact cause is unknown. Foreground guidance reduces unnecessary app switching but cannot guarantee survival or banner/SMS delivery.

The final offline suite includes 167 Python tests and nine real Linux PTY scenarios in five PTY test methods. It covers all three button selections, arrows/Tab/Shift+Tab, six-digit validation and masking, explicit SMS fallback, cancellation, resize and complete terminal mode/cursor/alternate-screen restoration. Synthetic wire regressions cover exact push/SMS endpoints and headers, accepted-only status, errors without secret leakage and no retries. Existing marker preservation/reentry, schema2 boundary, signing and protected-app tests remain enabled. Source and extracted archive are checked under actual Alpine 3.14 x86 Python 3.9.17 with cryptography 3.3.2, separate CPython 3.9.25 and host Python 3.12, with network and DNS blocked. The Rust install executable and unsigned standalone IPA remain byte-identical. Download only, no new authorization grant or run command accompanies this revision.

Push acceptance correction and plain progress rendering, December 3

This section supersedes the preceding XMLUI-rejection and HTTP-200-only push descriptions. The owner confirmed the phone received a push after our client aborted on HTTP 200. This proves that request delivery worked and the client response check blocked code entry incorrectly. The exact response bytes were not captured, so its precise body shape remains unknown. Removing a successful request's XMLUI heuristic fixes that false rejection without changing its endpoint, method, headers, anisette identity, or code-validation protocol. Every 2xx transport result now advances to code entry for empty, opaque, XMLUI, malformed presentation XML, or plist-without-ec bodies. Transport acceptance is not proof of notification delivery. Explicit numeric structured Apple errors and bounded response-size checks remain enforced.

A transient push-request HTTP/network failure now keeps manual-code entry and the explicit SMS button in the same in-memory challenge. It does not resend, restart account login or select SMS automatically. Explicit account/session rejection, HTTP 401/403, structured numeric Apple errors and trust/TLS failures remain fatal. Verification itself still checks the submitted code normally; only a successful verification permits its required login continuation. Consumed attempt markers are unchanged. The prior wifi-03 authorization remains consumed. No new authorization grant or run command accompanies this update.

Plain progress logs now use the existing bundled Arabic shaping dependencies once per output line. Short Arabic statements and Latin identifiers/numbers appear on separate lines. Wrapping measures display cells before shaping and keeps word boundaries, reserves a terminal cell against implicit autowrap, follows terminal resizes and elides a single word that cannot fit rather than splitting it across lines. Native helper output is captured and only its fixed successful status grammar and sanitized device display fields are rendered; raw errors or unknown subprocess output are not echoed. Pre-dependency bootstrap text stays short Latin-only. This changes presentation only, not pairing, device operations or protected app boundaries.

All 177 tests pass for both source and extracted archive under actual Alpine 3.14.10 x86 Python 3.9.17/cryptography 3.3.2, CPython 3.9.25 and CPython 3.12 with connections and DNS blocked. This adds coverage for every 2xx status with five presentation body shapes, non-2xx and account errors, same-session code/SMS after push failure, no retry, masking and cancellation. Real PTY coverage includes the previous nine TUI scenarios plus plain progress rendering at widths 24, 12 and 5. Mocked width tests also cover wide/combining characters, control stripping and resize. Python byte compilation and shell syntax pass. Native binary and unsigned standalone IPA are byte-identical. No Apple authentication, provisioning, device call, install or attempt-marker reset was performed; physical iSH rendering and this revised flow still need owner testing after separate explicit approval.

Same-session resend, switching and Latin TUI, December 3

This section supersedes earlier single-delivery and Arabic TUI descriptions. The physical phone showed fully reversed and disconnected Arabic. Because actual iSH rendering cannot be verified from the build host, every production TUI title, field label, button, status, help line, validation error and footer now uses short English/Latin text. TUI presentation does not call bidi or reshaper at all. Account/password/code buffers are unchanged and are never transformed, including names containing Arabic. Trusted phone buttons contain only an ASCII masked tail. The independent plain-progress renderer is unchanged and remains separate from the full-screen TUI. Linux PTY output is tested, but no physical iSH appearance or Arabic fix is claimed verified.

After a deliberate initial delivery, code entry has explicit resend and switch actions in the same live account object. Later deliveries require a separate cancel-first confirmation (Back to code is initially focused). Repeated Enter never defaults to a resend. A shared monotonic 30-second cooldown and four-delivery total cap cover both SMS and push, including failed delivery requests. Switching does not bypass these bounds. While cooling down or at the cap, code entry and cancellation remain available. After 24 local code-screen actions the flow stops; there is no wait loop or automatic retry. Requests are single-shot, never automatic. SMS resends reuse the actual server-selected trusted ID; UI list positions are never sent as phone identifiers. Wrong codes, verification errors, security/rate-limit flags, HTTP 429, account/session rejection and trust/TLS errors stop without another SRP or automatic fallback. The only SRP continuation is after successful mandatory verification.

Fresh public protocol audit read SideStore/SideSign main Sources/DeveloperPortal/Authentication.swift and SideStore/AltSign develop Sources/ALTAppleAPI+Authentication.swift. Those current files still contain the older POST-plist /auth/verify/phone/put?mode=sms path with serverInfo phoneNumber.id. They are not evidence that our JSON PUT is wrong, and their guessed-ID fallback was not copied. The merged JSON correction in https://github.com/rileytestut/AltSign/pull/62 explicitly changes the request to PUT https://gsa.apple.com/auth/verify/phone with JSON phoneNumber.id and mode sms, and verification to POST https://gsa.apple.com/auth/verify/phone/securitycode with securityCode.code and the same ID/mode. That is already the exact local wire format, so this build does not claim to fix an incorrect SMS method/body. The local authenticated GET /auth number discovery path is unchanged. Public-source number parser aliases phoneNumbers and phoneNumber are now additionally accepted alongside trustedPhoneNumbers and trustedPhoneNumber; IDs remain validated positive integers from the server, not guessed. We did not start using push XMLUI as JSON number discovery and did not add an unsolicited trusteddevice GET. Actual response bytes from this phone's missing SMS were not captured, so the delivery cause and whether this phone needed a parser alias remain unknown. The proven local usability defect was the missing SMS code-screen resend/switch actions.

The confirmed-working push trigger, all-2xx opaque presentation acceptance, bag-resolved GET, identity headers, code-validation protocol, one-use marker, schema2 pairing and standalone app boundaries are preserved. Explicit securityCode lock/cooldown/too-many flags are now rejected even in an HTTP-success or otherwise active-code response. No account authentication, provisioning, connected-device call, installation, marker reset or authorization grant was performed for this build. Download only; no run command is supplied. An updated script cannot patch an already-running authentication process or resurrect its in-memory context.

Source and extracted-package offline suites each pass 194 tests under actual Alpine 3.14.10 x86 Python 3.9.17/cryptography 3.3.2, CPython 3.9.25 and host CPython 3.12. Connection and DNS access are sealed by an audit hook. Sixteen real PTY scenarios per suite include masked code entry, resend/switch navigation, cancel-first confirmation, resizing, cancellation, terminal raw-mode/cursor/alternate-screen restoration and separate plain-progress width cases. Additional mocked tests cover exact repeated PUT/POST wire payloads, server ID82 (not index1), both-direction switching, shared cooldown/cap, 429, wrong code, confirmation cancellation, no automatic retry and no TUI bidi transformation. Python compilation, shell syntax and all pins pass. Native executable and unsigned test IPA remain byte-identical. Physical iSH delivery, rendering, signing and installation remain unverified.


HTTP 200 code-entry correction (offline verified)

Both eb04c722 and be722fb0 had identical trusted-device push send, raw GET,
HTTPS transport, error parser and verification implementations. Immutable
launchers and archives match their published SHA256 values and vendor pins.
There is no proven push-source or dependency regression between them.

A successful opaque push body larger than 65536 bytes previously hit a stale
second size check, even though HTTPS accepts bounded bodies up to 4 MiB. This
raises twofactor-request-size before code entry. The old safe summary hid that
reason, reproducing exactly the reported HTTP200 stop. That is a proven offline
bug, NOT a proven diagnosis of the physical device body, which was not captured.
The redundant 64 KiB push check is removed. Numeric structured account errors
remain fatal across the existing transport bound, and HTTP401/403/429, TLS,
untrusted endpoints and real protocol failures are not suppressed. No request
method, endpoint, header, anisette, SRP, SMS or delivery retry behavior changes.

The full production main function is exercised with synthetic local state,
independent SRP fixture proofs, a mocked HTTPS opener (not mocked push helper),
real response bytes/status, actual verification-code UI, typed code, validation
and successful SRP continuation. Empty, plist, XMLUI, opaque and large 2xx
bodies reach code entry and wait for typing. Two real PTY cases run the same
main path, verify waiting without input, code masking, resize and restoration.
No live Apple, provisioning or device traffic is allowed by the offline tests.

All normal and error presentation in the supported installer is English,
including translated native helper status and device labels. Raw native output
is never passed through. User-provided device values remain unchanged except
terminal-control sanitization, length bounds and width wrapping. No bidi or
Arabic-reshaping import remains in either presentation module. The native helper
binary itself is unchanged and is invoked only through captured output here.
Existing resend/switch confirmation, 30-second cooldown, four-request budget,
consumed-attempt marker and one-login policy remain intact. Download only.
Physical iSH rendering and this new build remain unverified.

App-token parser correction and automatic disclosure continuation, December 3

The owner physically confirmed that wifi07 received the push and successfully
entered its verification code. End-to-end 2FA works. The later failure was
apple-account-token/apptokens/InvalidFileException. Earlier speculation about
no 2FA or a trusted session is incorrect and is superseded by that confirmation.
This update does not change the working SRP/2FA request or verification flow.

Fresh public references were read at immutable revisions
https://raw.githubusercontent.com/SideStore/SideSign/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/DeveloperPortal/Authentication.swift
and
https://raw.githubusercontent.com/SideStore/AltSign/35b68f1aafaa038fd012b11d5acb71e6394c9c25/Sources/ALTAppleAPI+Authentication.swift
Both fetchAuthToken functions send the apptokens operation using the normal
GrandSlam POST envelope, not a newly invented fetchAuthToken HTTP endpoint.
The local bag-resolved gsService URL, checksum, app identifier, session key,
XYZ AAD, 16-byte IV and AES-GCM layout already match that protocol and remain
unchanged. Their parsePlistOrJSON supports property lists and JSON dictionaries.
They require t/<app>/token, not a mandatory decrypted status-code field, and
SideSign accepts date-valued expiry metadata.

A frozen synthetic system-OpenSSL AES-GCM fixture reproduces the reported
InvalidFileException after authenticated decryption of headerless XML dicts
and JSON. plistlib's automatic sniffing rejects those formats; explicit XML
format or JSON decoding succeeds. The same auto-sniffer also affected the outer
apptokens envelope. Both token-only parsing sites are corrected. Ordinary
SRP/2FA parsing is unchanged. Actual response bytes from the phone were neither
captured nor inspected, so the precise physical response format and which of
the two parsing sites failed are not proven. No endpoint or crypto adjustment
is inferred from the exception.

Token parsing is bounded, dictionary-only, supports XML with or without its
header/wrapper, binary plist and JSON, and never logs body/plaintext/token
contents. XML data is base64-decoded only once by plistlib. Arbitrary base64
plaintext and JSON string et values are rejected, not guessed or retried.
Empty/malformed/oversized data, entity declarations, invalid GCM tags, explicit
non-success status and missing/non-string/control-containing tokens stop.
An absent redundant status-code is allowed only after a successful outer GSA
status and authenticated decryption with a valid t/<app>/token. Optional expiry
metadata handles native plist dates and ISO8601 dates without failing a valid
token over irrelevant metadata. Diagnostics identify response/decrypt/parse/
fields using fixed safe reasons and exception classes only.

At the owner's explicit request, the external attestation service URL and
privacy disclosure remain visible but no longer wait for Enter. The credential
form still requires explicit submission; marker creation still happens only
immediately before the single account attempt. Cancellation at credentials does
not consume the attempt. Consumed markers, Wi-Fi schema2 pairing, protected-app
isolation, no automatic login retry/resync, code UI, push acceptance and explicit
resend controls are unchanged. Fifteen frozen production AST fingerprints
verify the working authentication, 2FA, delivery and app-isolation functions.

The suite exercises production main, real SRP proofs, independent system-
OpenSSL CBC SPD and GCM token fixtures, mocked HTTPS opener below the real
request and transport parser, actual code form, successful 2FA continuation,
real get_app_token and receipt of its exact token at the provisioning boundary.
It stops before any real provisioning. Rejections retain the consumed marker,
clear account RAM, write no session/signing key, never retry and never provision.
Two additional real-terminal cases reach credentials without any disclosure
keystroke, type credentials, mask the 2FA code, resize, decode headerless XML or
JSON tokens and restore terminal modes. Nineteen independent crypto fixtures
and their offline system-OpenSSL generator are bundled for reproducibility.
No Apple authentication, provisioning, device/install call, marker reset or
new grant was made. Download only. The new build is not physically tested.


Developer-provisioning compatibility and safe diagnostics

The owner reports wifi08 reached developer-provisioning after app tokens. No
physical exception class, resultCode, response bytes or exact failing operation
was supplied. This release does not claim to identify the physical root cause,
and does not infer a cached account or absent 2FA from unseen prompts.

Fresh public SideSign and AltSign developer-service implementations were read.
Developer requests now include their Xcode user agent, plist accept/language,
app identifier, existing Xcode version, provider client-info, and locale fields.
Known numeric routing/account header fields are normalized; malformed header
values fail locally. addDevice includes the reference DTDK_Platform=ios field.
Developer response decoding explicitly accepts XML (including headerless plist
or dict), binary plist and JSON dictionaries with a 4MiB bound. Empty, entity,
non-finite JSON and non-dictionary inputs are rejected. JSON certificate DER
strings are strictly base64-decoded once; plist data is already bytes.

The old plistlib auto-sniffer reproducibly rejects synthetic headerless-dict
and JSON portal responses with InvalidFileException. Missing Xcode metadata
and absent per-operation diagnostics are verified source-level differences.
Neither observation proves what happened on the phone. Existing legacy
certificate list/submit endpoints and reuse-first CSR-once matching are kept.
Current public clients also have v1 certificate-list and direct certificate
response variants; this patch does not speculate that those caused wifi08,
add paid-team hosts, or change the existing certificate request sequence.

Every main provisioning phase now has a fixed allowlisted substage. Portal
transport, headers, body encoding, response parsing and rejection are separate;
safe diagnostics preserve the deepest substage plus the fixed portal operation.
Only a bounded numeric developer code, HTTP status, fixed exception class and
allowlisted endpoint are reported. Upstream messages, response contents, team,
account, device, key, certificate, profile, token and URL query data are never
logged or retained in DeveloperError. No automatic retry, revoke or reset.

Additional full-main tests do not replace DeveloperSession or provisioning
helpers. They run real SRP, independently generated OpenSSL SPD/GCM fixtures,
the real 2FA form, the real app-token path, all provisioning requests, actual
RSA-key/CSR creation, synthetic certificate issuance and profile decoding.
Only the HTTPS opener/provider/local device-info helper are synthetic; the
test stops before local signing to avoid pretending a profile is genuine.
All five portal encodings reach profile decoding. Every portal operation is
also rejected independently, with tests for HTTP 401/403/429/500, malformed
responses, unsafe headers, ambiguous teams, key errors, certificate reuse,
CSR-once, no revoke/retry/install/session, consumed marker and RAM cleanup.
Two additional real-terminal cases type credentials and code, complete portal
provisioning, resize and restore terminal modes with no disclosure Enter.

Working SRP, push/2FA, app-token crypto/parser, explicit code-send controls,
automatic anisette privacy disclosure, schema2 Wi-Fi pairing, test-app bundle
isolation and one-use attempt boundaries are unchanged. Fifteen frozen working
authentication/isolation AST fingerprints still pass. The native helper and
unsigned IPA are byte-identical. Tests use blocked network and DNS on source
and extracted payload under Alpine 3.14 x86 Python 3.9.17/cryptography 3.3.2,
CPython 3.9.25 and CPython 3.12, plus compile and shell-syntax checks.

No Apple authentication/provisioning/account call, real device or install
call, marker reset, new grant, merge or release occurred. wifi08 stays consumed.
The artifact is download-only and physically untested. A later single account
attempt needs new explicit approval; no run command or grant is supplied.

Developer response wire decoding, wifi09 follow-up

The phone stopped on HTTP 200 at developer-list-teams / developer-response-parse
with UnicodeDecodeError. No body or Content-Encoding was captured. Gzip is a
reproduced candidate, NOT an established explanation for the physical failure.
No conclusion is drawn about a cached account or unseen 2FA prompts.

Fresh current public SideStore/SideSign (752d1ef) and SideStore/AltSign
(35b68f1) were fetched again. Both hand URLSession response Data directly to
plist decoders before JSON; neither requires an intermediate UTF-8 string.
Our urllib transport preserves the original bytes and now also preserves only
Content-Encoding metadata. Working authentication/token response bytes are
unchanged. Decompression is restricted to the developer response decoder.

One gzip member is decoded with standard-library zlib and a 4MiB output cap,
in addition to the existing 4MiB wire cap. Completion, CRC/trailer, no trailing
bytes, no nested member and no concatenation are required. No unbounded flush
or recursive decompression. Missing encoding metadata is supported through
wire magic; a stale gzip header with already-decoded bytes does not trigger
a second decompression. Unknown, stacked, duplicated and malformed encodings
fail locally without guessing or retrying. Binary plist is parsed as original
bytes before XML/entity checks; XML/headerless dictionaries and JSON remain
supported. Headers and response contents are never logged.

Synthetic frozen gzip fixtures were independently generated with system gzip.
Tests cover compressed XML/binary/JSON/headerless dictionaries, raw binary,
already decoded bodies, missing/stale/duplicate headers, exact output limit,
bombs, truncation, CRC/size mismatch, malformed bodies, nested/concatenated and
trailing streams. A full-main regression reproduces the old gzip-to-JSON
UnicodeDecodeError with HTTP 200 and the same operation/substage; the fixed
path completes all mocked provisioning steps through profile validation.
Real SRP/2FA/token code, one-use marker consumption and RAM cleanup run in that
regression. Additional terminal cases exercise compressed XML/binary responses.
All fifteen frozen auth/isolation AST fingerprints remain unchanged. There are
no new dependencies, endpoint changes or auth/device calls. Native helper and
unsigned IPA are unchanged. wifi09 remains consumed. This build is download
only, with no run command, grant/reset/retry, merge or published release. It is
not physically tested; a later account attempt requires explicit approval.

Certificate limit recovery, wifi10 follow-up

The device passed listTeams and stopped at submitDevelopmentCSR with result
7460. wifi10 is consumed. This update is BUILD ONLY and download-only. It has
not authenticated, listed a real account, provisioned a device, revoked a real
certificate, reset a marker or created a new approval.

The live main now uses certificate_choice.retrieve. The original pinned
certificate_once remains unchanged but is not called by main. All 15 frozen
auth/isolation pins, successful SRP/2FA/app-token bytes and cryptography remain
unchanged. English terminal output and test-app isolation remain unchanged.

First reuse a currently valid certificate only if its DER public key matches
the current private RSA-2048 key or a securely held local key. Fixed relevant
directories under ~/.mirsa are signcheck, keys, signing and identities.
The scan is nonrecursive, at most 64 directory entries and 32KiB per key.
Only matching key filenames in those directories are read, never session or
token files. Directories and keys must be private and owned by the process
user. Symlinks, nonregular files, oversized keys and unsafe permissions are
rejected. PEM and DER keys are supported; encrypted or unsupported keys are
not guessed. No key, certificate body, path, token or upstream error text is
printed or uploaded by this flow.

If initial CSR submission returns 7460, refresh the certificate list and
recheck keys. Otherwise show name, machineName, full serial and expiry when
actually available. Missing values explicitly say unavailable. Names can
come from the actual certificate subject when no API name is present.
ASCII-only bounded metadata prevents terminal escape, newline or bidi
injection. Duplicate names remain distinguished by full serial. Missing,
invalid or canonically duplicate serials cannot be selected for revocation.

Cancel is focused initially. Selection of one exact list entry is not consent:
a separate final confirmation repeats its metadata and warns that revoking a
Mirsa or SideStore certificate may stop those apps and other signed apps.
No is focused by default. Only explicit Yes sends exactly one revoke, using
the selected original server serial, then exactly one CSR resubmission.
Errors, a second quota result, cancellation or refusal stop without loops,
additional revocations or another authentication. Certificate unavailability
does not cause another CSR. A confirmed revocation cannot be undone on a
later signing error; the stop message no longer falsely claims none occurred.

Fresh public references were read, not inferred from a status code.
SideStore/SideSign 752d1ef602aa792a432ffa1e71646dc1ecf7363c and
SideStore/AltSign 35b68f1aafaa038fd012b11d5acb71e6394c9c25 currently use
modern certificates GET/DELETE services. Their modern identifier semantics
are NOT mixed with our already working QH65B2 legacy certificate listing.
The matching legacy contract was independently verified in Riley Testut's
AltSign 4281904f7a8db8ae5e9dd87f1969ee784abdf840:
POST ios/listAllDevelopmentCerts.action returns certificates;
POST ios/revokeDevelopmentCert.action takes teamId and serialNumber.
Both calls use the existing developer session, headers and bounded decoder.
https://github.com/rileytestut/AltSign/blob/4281904f7a8db8ae5e9dd87f1969ee784abdf840/AltSign/Apple%20API/ALTAppleAPI.m
https://github.com/SideStore/AltSign/blob/35b68f1aafaa038fd012b11d5acb71e6394c9c25/Sources/ALTAppleAPI%2BOperations.swift
https://github.com/SideStore/SideSign/blob/752d1ef602aa792a432ffa1e71646dc1ecf7363c/Sources/DeveloperPortal/Certificates.swift

Offline tests exercise real main, credential and working 2FA/token paths with
a synthetic portal, including quota, metadata gaps, duplicate names, exact
selection and separate confirmation, default No, decline, cancellation,
one revoke plus one resubmit, revoke rejection and a second quota rejection.
Real terminal cases cover default cancellation, declined final confirmation,
explicit confirmation and Ctrl+C, resize and terminal restoration. No live
account/device calls occur. Matching/expired/mismatched keys, bounded local
search and adversarial metadata are tested. Native helper and unsigned IPA
remain byte-identical. No merge, public release or real-phone verification.
Any later single Apple attempt requires fresh explicit approval.
