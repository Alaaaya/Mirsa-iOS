Staged native token session bridge, Dec 11

No publication, CI, installation, activation, real account access or live Apple authentication.
Worktree /home/kit/mirsa-token-native-dec11 based on c027aed.

Swift blocking methods, all call off main thread
SideloadService.validateDeveloperSession(_ stateJSON: String) throws -> [String: Any]
SideloadService.commitDeveloperSession(_ handle: String) throws -> [String: Any]
SideloadService.discardDeveloperSession(_ handle: String)

C ABI equivalents in rust-core/include/airlift.h
al_sl_validate_developer_session(state_json, prompt_cb, ctx, out_json, out_error)
al_sl_commit_developer_session(handle, out_json, out_error)
al_sl_discard_developer_session(handle)

Validation returns validation_handle (random32 lowercase hex), account (dictionary),
token_expiry (real Apple Unix seconds or 0 if absent), candidate_ttl_seconds (600).
Only one memory candidate exists. A later successful validation replaces pending
candidate, never active account. No candidate is persisted by Rust or Swift bridge.
Old active account survives invalid state, failed Apple validation, rejection,
discard, missing handle, expired candidate and receiver persistence failure.
Logout clears both candidate and active account.

Commit consumes candidate exactly once and publishes validated session. No network
or storage writes during commit. Caller must finish explicit foreground transcript
approval and checked atomic Keychain persistence first. Candidate may expire while
receiver is persisting: caller MUST handle commit error by checked rollback of its
prior blob, never assume activation succeeded. No direct activating import exists.
Restoration from checked persisted state uses validate then commit on every process
launch; token_expiry 0 is NOT a claim of indefinite Apple validity. A 600-second
candidate TTL is NOT the lifetime of the saved developer session.

Strict inner JSON exact required keys
schema_version integer1
email printable ASCII, 1..254 bytes, contains @, display hint ONLY
adsid decimal ASCII string 1..32, no leading zero except literal0
xcode_auth_token printable ASCII string1..16384
token_duration unsigned integer seconds0..31622400
token_expiry unsigned Unix seconds, 0 absent, otherwise strictly future
team_id ASCII alphanumeric1..32, exact match to Apple team
anisette_url exact HTTPS endpoint, no slash/query/userinfo; allowed:
https://ani.sidestore.io
https://new.ani.sidestore.io
https://mac-ani.jkcoxson.com
https://ani.iloader.app
anisette_state canonical padded base64 XML or binary plist. Exactly two entries,
keychain_identifier DATA16 and nonempty adi_pb DATA <=49152. Decoded plist <=65536.
JSON <=262144 bytes. Duplicate/unknown fields, passwords and cert keys rejected.

Python source mapping: DeveloperSession.app_token and .adsid, AppToken.duration
and .expiry, current provisioned RemoteV3AnisetteProvider._state and .url.
Python producer currently allows a broader duration/email syntax than Rust; producer
must constrain to these stricter bounds or native rejects safely.
No reads of real credentials, pairing files, or current account data occurred.

Uses actual isideload0.5.2 public DeveloperSession::new(AppToken, adsid, GrandSlam,
AnisetteDataGenerator). Typed anisette state validates identifier length BEFORE
upstream deserializer's fixed-array unwrap. Separate volatile attestation storage
avoids receiver Keychain writes during validation. Only read-only Apple lookup,
anisette client-info/header operations and listTeams are used; no Apple login,
2FA, CSR, certificate import/creation/revocation or identity() invocation.
Apple resultCode must explicitly equal0, errors field rejected, optional adsid
must match when supplied. Exact team membership is validated. listTeams normally
does NOT return Apple email or name, so email_verified=false always.

Account dictionary returned on commit and every imported accountInfo refresh:
email (unverified hint), email_verified=false, name="",
team_id/team_name/team_type from Apple, session_validated=true,
certificate_loaded=false, cert_serial="",
cert_status={"error":"Signing identity not imported"}.
No fabricated expiry, certificate, signing readiness or quota is returned.
Imported accountInfo revalidates Apple teams and never invokes identity().
Known Apple expiry or validation failure clears imported active session with
generic Sign-in needed error, no password fallback. Normal password login
implementation is unchanged (imported_token_expiry=None).
Native AppsStore must honor certificate_loaded=false and skip automatic
resignContainerIfCertChanged; that separate receiver integration is NOT in this patch.
No newly working user's native session is overwritten by staging alone.

Verification
Full genuine Rust cargo check --locked passed.
Full genuine cargo test --locked --lib passed251/251, including14 new focused tests.
Tests use synthetic token/plist data and mocked Apple response dictionaries,
NOT HTTP interception and NOT real Apple authentication.
Coverage includes strict schema/header/provider controls, future/unknown actual
expiry, fixed-array panic prevention, malformed/auth-failed/wrong-account/wrong-team
responses, account display-hint semantics, staged failure preserving old active
model, one-shot handle commit and distinct candidate TTL.
Source regression verifies imported accountInfo branches before identity(), and
read-only refresh contains no identity/login/CSR/revoke/certificate endpoint.
Real Swift/iOS compile, native runtime/Keychain atomicity and real iPad session
validation remain UNVERIFIED. No Swift compiler or iOS SDK is available here.
chub search isideload returned no docs; actual pinned crate source was inspected.
