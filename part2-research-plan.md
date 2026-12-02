# Part 2 — Research Plan: Apple ID login (SRP + anisette v3 + 2FA) in pure Python

Source: subagent research 2026-12-02 ~15:30. Verified against isideload 0.5.2 (the exact crate Mirsa rust-core uses) + Mirsa rust-core sideload.rs + docs/store-amd-authentication.md. Existing auth.py SRP core already matches isideload's crypto; gaps are transport headers, anisette provisioning, login state machine, 2FA, app-token derivation. No code copied.

## 1. GrandSlam SRP flow (gsa.apple.com)

### 1.1 URL bag (first step)
- `GET https://gsa.apple.com/grandslam/GsService2/lookup` → XML plist, top-level `urls` dict. Keys needed: `gsService`, `midStartProvisioning`, `midFinishProvisioning`, `trustedDeviceSecondaryAuth`, `validateCode`.
- Gap in auth.py: `AppleTransport.lookup()` fetches bag with NO headers. Fix: send base headers, return whole `urls` dict (not just gsService). Never hardcode service URLs; always resolve from bag.

### 1.2 Base headers (every GrandSlam plist POST/GET)
```
Content-Type: text/x-xml-plist
Accept:       text/x-xml-plist
X-Mme-Client-Info: <client_info from anisette server /v3/client_info>
User-Agent:        <user_agent from anisette server /v3/client_info>
X-Xcode-Version:   27.0 (27A5218g)
X-Apple-App-Info:  com.apple.gs.xcode.auth
Connection:        close
```
- Gap: auth.py exchange() sends `User-Agent: akd/1.0`, `Accept: */*`, no X-Mme-Client-Info / X-Apple-App-Info / X-Xcode-Version. Replace. The two X-Mme/User-Agent values come from the anisette server — use exactly what consented server returns, never hardcode.
- SMS endpoints use Content-Type/Accept: application/json instead.
- 429 handling: isideload retries plist POST on HTTP 429 only, bounded (err_429_retries). net.request() has no retry/status return — add bounded retry (suggest 3, short backoff) for 429 on GrandSlam only, never for auth failures.

### 1.3 init
POST {gsService}, XML plist: `{"Header": {"Version": "1.0.1"}, "Request": {"A2k": <client public ephemeral>, "cpd": <cpd>, "o": "init", "ps": ["s2k", "s2k_fo"], "u": <email exact bytes>}}`
Response `Response` dict: `s` (salt), `B` (server public, validate 1≤len≤256; srp lib rejects unsafe B), `i` (PBKDF2 iterations, accept 1000–1,000,000), `c` (client-challenge, echo in complete), `sp` ("s2k" or "s2k_fo" only), `Status.ec` (0=OK; non-zero=error EXCEPT hsc==434).
- Password key (already correct in auth.py:password_key): SHA256(password UTF-8); if sp=="s2k_fo", hex-encode digest first; then PBKDF2-HMAC-SHA256(digest, salt, iterations, 32).
- SRP params: RFC 5054 2048-bit group, SHA-256. isideload uses 32-byte random private `a`; auth.py uses os.urandom(256) — both valid. srp==1.0.22 `_pysrp` (User.start_authentication → A, process_challenge(salt, B) → M1, H_AMK, verify_session(M2), get_session_key()) is pinned pure-Python backend; keep forcing it (sys.modules["srp._ctsrp"]=None).
- **Resync (must be built in, not failure):** if `Status.hsc == 434`, response demands anisette resync. Extract `Status["X-Apple-I-MD-DATA"]` → base64 → sim; call provider resync(sim); then retry init ONCE with fresh CPD but SAME private `a` / same `A2k`. Gap: auth.py:_response() raises on any ec!=0 and srp_exchange() does init+complete inseparably — restructure so init is separate step retryable with fresh CPD, surface hsc/au to caller instead of collapsing to BoundaryError.

### 1.4 complete
POST {gsService}: `{"Header": {"Version": "1.0.1"}, "Request": {"M1": <SRP client proof>, "c": <c from init>, "cpd": <same cpd as init>, "o": "complete", "u": <email>}}`
Response: `M2` (server proof), `spd` (encrypted), `Status: {ec, au, hsc?}`.
- Verify M2 constant-time vs user.H_AMK, then verify_session(M2); session key K = user.get_session_key().
- Decrypt spd (already correct in auth.py:decrypt_payload): AES-256-CBC, key=HMAC-SHA256(K, b"extra data key:"), IV=HMAC-SHA256(K, b"extra data iv:")[:16], PKCS7 unpad → XML plist → SPD dict. Keep 1 MiB cap + type checks.
- SPD fields needed: `fn`, `ln` (display name), `adsid` (DSID), `GsIdmsToken`, `sk` (32-byte session key), `c` (data, echoed in app-token requests).

### 1.5 Outcome dispatch (Status.au / hsc)
| value | meaning → next state |
|---|---|
| au == "" | logged in |
| au == "trustedDeviceSecondaryAuth" | device 2FA (§3.1) |
| au == "secondaryAuth" | SMS 2FA (§3.2); start with number id 1, let user correct after listing |
| au == "repair" | no 2FA configured → treat as logged in |
| hsc == 200 | OK |
| hsc == 409 | 2FA code already sent → skip send, go straight to device-2FA verification |
| hsc == 434 | anisette resync (§1.3) |
| anything else | unknown → NeedsExtraStep / fail with fixed diagnostic, never reflect server text |

### 1.6 Session-token derivation (app token → DeveloperSession)
- App id "com.apple.gs.xcode.auth" (get_app_token("xcode.auth"); method prefixes com.apple.gs. unless present).
- checksum = HMAC-SHA256(sk, b"apptokens" || adsid || app) — one HMAC over three concatenated byte strings, no separators.
- POST {gsService}: `{"Header": {"Version": "1.0.1"}, "Request": {"app": [app], "c": <spd["c"]>, "checksum": <checksum>, "cpd": <fresh cpd>, "o": "apptokens", "u": <adsid>, "t": <spd["GsIdmsToken"]>}}`
- Response `et` (encrypted token) → AES-256-GCM: layout et[0:3]==b"XYZ" (also AAD), IV=et[3:19] (16 bytes), ciphertext+tag=et[19:]. Verified vs cryptography 3.4.8 source (aead.py AESGCM nonce 8–128 bytes) and live check on test venv: `AESGCM(sk).decrypt(et[3:19], et[19:], b"XYZ")` works. Do NOT use low-level Cipher+modes.GCM.
- Decrypted bytes = plist `{status-code: 200, t: {app: {token, duration, expiry}}}`. Return AppToken{token, duration, expiry}.
- DeveloperSession (Part 3 input) = token + adsid; requests add `X-Apple-GS-Token: <token>` + `X-Apple-I-Identity-Id: <adsid>` on fresh anisette headers, body base `{clientId: "XABBG36SBA", protocolVersion: "QH65B2", requestId: <uppercase UUID>, userLocale: ["en_US"]}`.

## 2. Anisette v3 provisioning
### 2.1 State (exact format)
```python
AnisetteState:
    keychain_identifier: bytes[16]  # fresh random on first creation, never rotated except force-reset
    adi_pb: bytes | None            # None until provisioning succeeds
```
- Persisted as XML plist with exactly those two keys under storage key `"anisette_state"` — same kv.anisette_state = base64(XML_PLIST) format HANDOFF.md documents for Mirsa app. Installer reads/writes through same storage app later uses (handoff path), so device attestation survives install.
- Derived (never stored): `md_lu = SHA256(keychain_identifier)` (hex in headers), `device_id = str(uuid.UUID(bytes=keychain_identifier))` (canonical hyphenated UUID).
- Do NOT send real device serial. isideload comments out X-Apple-I-SRL-NO; Mirsa passes serial "0" — keep it.

### 2.2 Server endpoints (v3, from isideload remote_v3/mod.rs)
Base URL = consented server from anisette.py:servers() + consent_record() — never hardcode isideload default https://ani.iloader.app. All plain HTTPS JSON except last (WebSocket):
| method | URL | body → response |
|---|---|---|
| GET | {url}/v3/client_info | → {"client_info": str, "user_agent": str} — feeds §1.2 base headers |
| POST | {url}/v3/get_headers | JSON {"identifier": b64(keychain_identifier), "adi_pb": b64(adi_pb)} → {"X-Apple-I-MD-M": machine_id, "X-Apple-I-MD": one_time_password, "X-Apple-I-MD-RINFO": routing_info}; or {"result": "error", "message": ...} — if message contains -45061, state incorrectly provisioned → reprovision with force-reset |
| POST (resync) | {url}/v3/get_headers | same body PLUS {"sim": <base64 from §1.3>, "device_id": <device_id>, "md_lu": <hex(md_lu)>} |
| WSS | {url}/v3/provisioning_session | https:// → wss://; JSON text-message dialogue (§2.3) |

### 2.3 Provisioning dialogue (WebSocket)
Server drives; client responds:
1. Server {"result": "GiveIdentifier"} → client sends {"identifier": b64(keychain_identifier)}.
2. Server {"result": "GiveStartProvisioningData"} → client POST {midStartProvisioning} (bag URL) with empty {"Header": {}, "Request": {}} + headers X-Apple-I-MD-LU: hex(md_lu), X-Mme-Device-Id: <device_id> → response field spim → client sends {"spim": spim}.
3. Server {"result": "GiveEndProvisioningData", "cpim": <str>} → client POST {midFinishProvisioning} with {"Header": {}, "Request": {"cpim": cpim}} + same two headers → response ptm, tk → client sends {"ptm": ptm, "tk": tk}.
4. Server {"result": "ProvisioningSuccess", "adi_pb": b64} → store adi_pb, persist state, close socket.
5. Errors (fail closed, fixed diagnostic): Timeout, InvalidIdentifier, StartProvisioningError{message}, EndProvisioningError{message}.
- Ordering: provisioning needs GrandSlam bag (midStart/FinishProvisioning), so build order: GrandSlam client → provision anisette → fetch headers → SRP login. Retry (isideload): up to 3 attempts — load state → get_headers → if NeedsProvisioning or IncorrectlyProvisioned (-45061) → provision (force_reset=True only for incorrect case) → retry.

### 2.4 CPD — reconcile with auth.py
isideload builds CPD as fixed fields PLUS only anisette headers it actually has:
```python
cpd = {"bootstrap": "true", "icscrec": "true", "loc": "en_US",
       "pbe": "false", "prkgen": "true", "svct": "iCloud",
       "X-Mme-Device-Id": device_id,
       "X-Apple-I-MD": one_time_password,
       "X-Apple-I-MD-M": machine_id}
```
Values are plist strings ("true"/"false", not booleans) — auth.py already does this. X-Apple-I-MD-RINFO and X-Apple-I-MD-LU NOT in login CPD (commented out in isideload); RINFO added only to 2FA headers (§3). Gap: auth.py:CPD_KEYS is superset (X-Apple-I-Client-Time, X-Apple-I-TimeZone, X-Apple-I-SRL-NO, X-Apple-Client-App-Name…) — prune to exactly keys above plus RINFO only where §3 says, never send invented value for key server didn't return.

### 2.5 Freshness
Anisette data expires after 60s (needs_refresh: age>60s). Cache in memory only; re-fetch get_headers before each GrandSlam step (init, complete, 2FA, app token) when cached copy older than 60s. OTP effectively single-use-per-minute — never reuse stale CPD across slow 2FA wait.

### 2.6 What pure Python + cryptography 3.4.8 covers
Everything in §2 except WebSocket transport: hashlib, uuid, base64, json, plistlib, os.urandom, cryptography (AES-CBC §1.4, AES-GCM §1.6). One new dependency-free build: WebSocket client (new websocket.py): RFC 6455 over stdlib ssl+socket — HTTP Upgrade with Sec-WebSocket-Key, validate Sec-WebSocket-Accept == base64(SHA1(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")), masked client text frames, ping/pong, close handshake, fragmented-message reassembly. ~150 lines, no third-party package on device.

## 3. Two-factor authentication
Login is a state machine, not single call (isideload LoginState, max 15 loop iterations). States: LoggedIn, NeedsDevice2FA, NeedsDevice2FAVerification, NeedsSMS2FA(id), NeedsSMS2FAVerification(id), NeedsUnknown2FA, NeedsExtraStep(msg), NeedsLogin (re-run SRP from scratch with same password after code verifies).

### 3.1 Trusted-device push (preferred)
Common 2FA headers (both paths), built from SPD of completed SRP exchange — build_2fa_headers() fails cleanly if no SPD:
```
<anisette headers: X-Mme-Device-Id, X-Apple-I-MD, X-Apple-I-MD-M> (fresh, §2.5)
X-Apple-Identity-Token: base64("<adsid>:<GsIdmsToken>")
X-Apple-I-MD-RINFO: <routing_info from get_headers>
```
- Send: GET {trustedDeviceSecondaryAuth} (bag URL) with those headers → push to trusted devices.
- Verify: GET {validateCode} (bag URL) with those headers PLUS header `security-code: <6-digit code>` → plist response; check Status.ec. ec==-21669 → wrong code: stay in NeedsDevice2FAVerification, let user retry (bounded). Success → NeedsLogin (full SRP re-login same password).
- hsc 409 shortcut (§1.5): if login already reported code sent, skip send step.

### 3.2 SMS
- List numbers: GET https://gsa.apple.com/auth with §3.1 headers but Content-Type/Accept: application/json → JSON trustedPhoneNumbers: [{numberWithDialCode, lastTwoDigits, pushMode, id}]. URL hardcoded in isideload, not from bag — keep hardcoded, require_https against {gsa.apple.com}.
- Send: PUT https://gsa.apple.com/auth/verify/phone, JSON {"phoneNumber": {"id": <id>}, "mode": "sms"}.
  - 2xx → sent, go to verification.
  - HTTP 412 with JSON {mode: "sms", type: "verification", authenticationType: "hsa2", trustedPhoneNumber.id==<id>, securityCode: {length: 6, tooManyCodesSent: false, tooManyCodesValidated: false, securityCodeLocked: false, securityCodeCooldown: false}} → challenge already active → proceed to verification without sending.
  - serviceErrors[] codes: -28248 → method not usable, fall back to offering user another method (NeedsUnknown2FA); -22979 / -22981 → Apple refused new SMS but last code still valid → proceed to verification; anything else → fail closed.
  - (Bag secondaryAuth GET commented out in isideload 0.5.2 — do NOT "restore" it; /auth/verify/phone endpoints are observed path.)
- Verify: POST https://gsa.apple.com/auth/verify/phone/securitycode, JSON {"securityCode": {"code": <code>}, "phoneNumber": {"id": <id>}, "mode": "sms"} → success → NeedsLogin; -21669 → retry same state, bounded.
- Code format: exactly 6 ASCII digits, trimmed; reject anything else locally before any request.

### 3.3 2FA prompt (wizard/CLI contract)
Login loop needs callback, like isideload TwoFactorCallback / Mirsa sideload.rs two_fa closure. User reply one of: code:<6 digits>, sms:<id>, devices (send to trusted devices), resend, abort. Wizard must present: trusted-device option, numbered SMS list (show only lastTwoDigits + dial code, never full number in logs), resend/abort. Callback receives {last_error, unknown, sms, numbers, selected_number_id} so UI can adapt. No code ever logged, stored, or sent anywhere except two verify endpoints.

### 3.4 "Trust token" — what is stored (and what is not)
There is NO separate persistent trust token in GrandSlam flow. After 2FA + re-login, fresh SPD (new GsIdmsToken, sk, c) IS the session, lives in RAM only (AppleAccount.spd). Only thing written to disk is anisette state plist (§2.1) — device attestation, no account data. Matches Mirsa iOS model (HANDOFF.md: app stores email+password, re-logs in on cold launch; Rust holds AppleAccount/DeveloperSession in RAM). Do NOT invent session-token file. Wizard holds live session in memory for run; Part 5's approved transient Setup handoff (email+password+key+pairing, deleted after install) lets installed Mirsa app re-login by itself. (Do NOT confuse with Store/idmsa X-Apple-ID-Session-Id/scnt cookie flow on auth.itunes.apple.com — different protocol, not used here.)

## 4. Files: extend vs new, signatures
**Extend auth.py** (SRP core correct; add orchestration) — or split into new grandslam.py (recommended: keeps auth.py to SRP/login logic). GrandSlam(client_info), fetch_url_bag()->dict, get_url(key)->str, plist_request(url, body, extra_headers=None, retries=3)->dict, base_headers(sms: bool)->dict, check_error(resp)->dict (raises on ec!=0, returns hsc/au to caller).
AppleAccount: __init__(email, anisette_provider, grandslam); login(password, two_factor_callback)->LoginState (§3 loop, max 15 iterations); login_inner(password)->LoginState (init [+434 resync retry] → complete → SPD → dispatch §1.5); send_trusted_device_2fa(), verify_trusted_device_2fa(code)->LoginState, send_sms_2fa(id)->LoginState, verify_sms_2fa(code, id)->LoginState, get_trusted_numbers()->list[TrustedNumber], build_2fa_headers(anisette_data)->dict, get_app_token(app="xcode.auth")->AppToken{token, duration, expiry}, get_name()->(first, last) (spd["fn"]/spd["ln"]).
decrypt_gcm(et, sk)->bytes (validate et[:3]==b"XYZ", len≥35, sk 32 bytes; AESGCM(sk).decrypt(et[3:19], et[19:], b"XYZ")).
Keep srp_exchange() as low-level primitive (fix per §1.3: split init/complete, return hsc), or keep for tests and have login_inner() use split steps. Keep password_key() and decrypt_payload() unchanged. Keep consent=False guard — no login without explicit consent.
**Extend anisette.py** (discovery+consent exist; add v3): AnisetteState: new()->AnisetteState, is_provisioned()->bool, get_md_lu()->bytes, get_device_id()->str, to_plist_bytes()->bytes, from_plist_bytes(b)->AnisetteState (reject keychain_identifier ≠16 bytes). RemoteV3AnisetteProvider: __init__(url, storage, serial_number="0"), get_client_info()->{client_info, user_agent}, get_anisette_data()->AnisetteData|NeedsProvisioning|IncorrectlyProvisioned, resync(sim)->AnisetteData, provision(grandslam, force_reset=False), fetch_headers(sim=None)->AnisetteDataResponse, provisioning_headers(state)->{X-Apple-I-MD-LU, X-Mme-Device-Id}. AnisetteData: get_headers()->dict, get_client_provided_data()->dict (§2.4), needs_refresh()->bool (age>60s). Reuse servers()+consent_record() as gate: no provisioning contact before consent_record() passes, never send password/token/code to anisette server — only identifier/adi_pb/spim/ptm/tk.
**New websocket.py** (stdlib only): WebSocketClient: connect(url, timeout=30), send_text(str), recv_text()->str|Close, close(); plus unit-testable encode_frame(payload, mask)/decode_frame(buf) helpers. Handle ping→pong, fragmented text frames, close handshake.
**Extend net.py**: add request_plist()-style path or extend request() with optional retries + status surfacing for 429 rule; add gsa.apple.com to per-call host allowlist (calls pass hosts= explicitly — GrandSlam passes {gsa.apple.com}; anisette server host from consented URL, validated by require_https). WebSocket traffic bypasses urllib by design (raw ssl/socket in websocket.py) — that module must do its own require_https-equivalent check on wss:// URL.
**Extend runtime.py**: remove two auth blockers once implemented ("Anisette v3 … not implemented", "Trusted-device/SMS 2FA … not implemented"); doctor() probes new modules (websocket stdlib — always importable; keep srp._pysrp probe). Keep require_installer() failing until signing (Part 4) lands.
**Extend api.py + web/**: remove "apple" from UNIMPLEMENTED; flip capabilities.steps.apple to true only when Part 2 code present and unit-tested; add POST /api/apple (start login; password in 16 KiB JSON body, never logged) plus 2FA prompt round-trip (second POST or prompt field on same route — decide at implementation; frontend must not render password/2FA fields while apple capability false); add fixed event codes for apple stages to Session.record() allowlist. Do NOT widen 16 KiB body limit or 30-min session expiry without note.
**Extend __main__.py**: add CLI command mirroring pair/install-device (suggest `apple-login`, reading password from stdin/TTY, never from argv) for headless testing; servers already exists for discovery/consent display.
**Tests — extend tests/test_core.py (AuthTests, currently offline FakeApple SRP fixtures + fixtures/srp-own-engine.json):** bag fixture + missing-key error; init→complete happy path with fake transport (reuse FakeApple pattern); hsc 434 resync retry (assert same a/A2k, fresh CPD, second init); hsc 409 → device-verify state; 2FA state machine with scripted callback (device send→verify→re-login; SMS list→send→verify; -21669 retry; abort); get_app_token against locally-constructed GCM vector (encrypt with cryptography in test, decrypt via new code); anisette state plist round-trip + 16-byte rejection; websocket.py frame encode/decode against local socketpair (no network); provisioning message sequence against fake WS server on loopback socket; GCM/CBC vectors. No test may contact Apple or real anisette server. (test_device.py pattern — 21 offline tests — is the model.)

## 5. Hard limits + honest fallback
1. No local ADI provisioning. Anisette server mandatory: client's spim/ptm/tk exchange only works because server holds provisioned ADI side. No pure-Python way to mint adi_pb locally. Fallback: if no consented server reachable, stop with clear message (anisette_unavailable) — never fabricate anisette data, never fall back to v1 (auth.py already forbids it), never silently use another server.
2. No third-party HTTP/WebSocket libraries. requests/httpx/websocket-client not installed, cannot be installed on device. urllib + hand-rolled RFC 6455 only. WebSocket client is highest-risk new code — test against real anisette server before any claim; fragmentation/ping edge cases likely failure modes.
3. TLS trust unverified on-device. isideload pins Apple Root CA (DER) for GrandSlam TLS. a-Shell ssl uses iOS system store; whether gsa.apple.com validates from inside a-Shell Python is unconfirmed. Fallback: ship Apple Root CA-G3 DER in installer payload (public cert, SHA-pinned) and pass as cafile if default verification fails. Read exact root from isideload cert_identity.rs::APPLE_ROOT before choosing which cert to pin — do not guess.
4. SRP speed. _pysrp pure Python; 2048-bit modular exponentiation takes seconds, not ms. Acceptable for one login; do not "optimize" by weakening parameters.
5. Session lifetime vs wizard. Wizard HTTP session expires after 30 min (api.py); slow 2FA round-trip can outlast login flow if login state tied to HTTP session. Either decouple AppleAccount object from HTTP session or extend TTL for apple stage — decide at implementation, document choice.
6. Apple-side rate limits/lockouts. Repeated bad passwords/codes trigger 429, -21669, "too many codes", can lock account or terminate challenge. Never blind-retry password/code. Bound loop (15 iterations total, per isideload), surface Apple's numeric code + fixed message, stop.
7. No proof without real thing. Unit tests prove protocol shape only. Login, provisioning, 2FA delivery, app-token round-trip only verifiable on iPhone with real Apple ID + real consented anisette server. Implementation must not claim "login works" until device test passes.
8. Memory hygiene. Python strings cannot be securely erased from RAM (already documented in auth.py). Password lives in memory whole login loop (SRP + possible 2FA + re-login), dropped (rebind None, discard AppleAccount on session end) — no forensic-erasure claim.
9. a-Shell can be suspended/killed by iOS. Killed wizard loses in-memory session; resume = fresh login (password re-entry). Design must tolerate — no half-logged-in state persisted to disk.

## 6. Security boundaries (non-negotiable, from HANDOFF.md / API_CONTRACT.md)
- Password: to Apple SRP only, in memory only, for login loop duration; discarded on success, expiry, sign-out, terminal failure. Only persistence is already-approved transient Setup handoff (Part 5), which embeds it in signed IPA and deletes afterwards. Never log, never send to anisette server, never in URL/cookie/diagnostic.
- Anisette server: receives IP + device attestation (identifier, adi_pb, spim, ptm, tk) and nothing else — no password, token, 2FA code, ever. Consent (consent_record, "I AGREE"/"موافق") required before first contact; server never silently rotated.
- Tokens: GsIdmsToken, sk, app tokens, SPD live in RAM only. No token file, no token in logs, no token in HTTP responses to wizard frontend beyond "logged in as <name>".
- Email: exact UTF-8 bytes, no trim/normalize/lowercase anywhere (HANDOFF.md: User@Example.test ≠ user@example.test; storage key sha256(exact email bytes)).
- Errors: fixed diagnostic strings + numeric codes only. Never reflect Apple server text, payloads, challenges, account identifiers into logs/alerts/API responses.
- No new trust: no hardcoded anisette server, no anisette URL failing require_https, no bag URL outside gsa.apple.com, no redirects carrying auth (RestrictedRedirect rule).

## 7. Suggested build order inside Part 2 (each step independently testable)
1. grandslam.py transport + bag + base headers + 429 retry (offline: fake bag/transport).
2. websocket.py + anisette state + get_client_info/get_headers (offline: fake WS server on loopback).
3. Provisioning dialogue against fake WS server, then (device-only) against real consented server.
4. login_inner() with 434 resync path (offline fake transport).
5. 2FA state machine + callback (offline scripted callback), then device test with real code.
6. get_app_token() + GCM decrypt (offline vector first, real account second).
7. Wire api.py (POST /api/apple, capability flip) + __main__.py apple-login + runtime.py blocker removal — only after 1–6 pass offline; flip wizard capability only after device login test passes.

## 8. Open questions (answer on device, not guessable)
- Does ssl.create_default_context() inside a-Shell validate gsa.apple.com, or is pinned Apple Root CA (§5.3) needed?
- Does consented anisette server's /v3/client_info return usable client_info/user_agent, and does /v3/get_headers return all three headers?
- Does provisioning WebSocket handshake succeed from a-Shell's network (LocalDevVPN on, loopback wizard unaffected)?
- After real trusted-device 2FA + re-login, does get_app_token("xcode.auth") return status-code 200 — the gate for Part 3?
