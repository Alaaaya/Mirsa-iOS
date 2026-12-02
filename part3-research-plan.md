# Part 3 — Research Plan: Free Apple ID certificate + UDID + provisioning profiles (pure Python)

Source: subagent research 2026-12-02 ~15:30. Read from isideload 0.5.2 (the crate Mirsa rust-core depends on), Mirsa rust-core sideload.rs, ashell-installer mirsa_ashell/. No code copied — protocol shapes only.

## Verdict
Feasible in pure Python, zero new dependencies. Only crypto gap: CMS (.mobileprovision) content extraction + signature verification needs a small hand-written DER parser (~150 lines) because cryptography 3.4.8 cannot do it.

## 1. Developer-services API (undocumented, Xcode's private API)
- Host: `https://developerservices2.apple.com/services/QH65B2/{ios/}<Endpoint>.action?clientId=XABBG36SBA`
- `ios/` segment present for all endpoints EXCEPT `listTeams`.
- POST, XML plist body, XML plist response. No explicit Content-Type (fallback `text/x-xml-plist`).
- Envelope keys: `clientId="XABBG36SBA"`, `protocolVersion="QH65B2"`, `requestId`=fresh upper UUID v4, `userLocale=["en_US"]`.
- Headers every call: fresh anisette headers (`X-Apple-I-MD`, `X-Apple-I-MD-M`, `X-Apple-I-MD-LU`, `X-Apple-I-MD-RINFO`, `X-Apple-I-Client-Time`, `X-Apple-I-TimeZone`, `loc`, `X-Mme-Device-Id`, `X-Apple-I-SRL-NO`, `X-Apple-Client-App-Name`) + `X-Apple-GS-Token: <xcode.auth app token>` + `X-Apple-I-Identity-Id: <adsid>`. Fetch fresh anisette per request — never cache CPD.
- Response: `resultCode` (0=success); error gives `resultString` + `userString`. Known codes: 7460 (max certs), 35 (device already registered).

### Endpoints
| Endpoint | Body keys | Response |
|---|---|---|
| `listTeams` | — | `teams` → [{teamId, name, type, status}] |
| `listAllDevelopmentCerts` | teamId | `certificates` → [{name, certificateId, serialNumber, machineId, machineName, certContent (DER), certificatePlatform, certificateType, status, statusCode, expirationDate}] |
| `submitDevelopmentCSR` | teamId, csrContent (PEM), machineName, machineId (fresh upper UUID) | `certRequest` → {certRequestId} |
| `revokeDevelopmentCert` | teamId, serialNumber | resultCode only |
| `listDevices` | teamId | `devices` → [{name, deviceId, deviceNumber (=UDID), status}] |
| `addDevice` | teamId, name, deviceNumber (=UDID) | `device` |
| `listAppIds` | teamId | {appIds: [{appIdId, identifier, name, features, expirationDate}], maxQuantity, availableQuantity} |
| `addAppId` | teamId, identifier, name | `appId` |
| `updateAppId` | teamId, appIdId + feature keys | `appId` |
| `deleteAppId` | teamId, appIdId | — |
| `downloadTeamProvisioningProfile` | teamId, appIdId | `provisioningProfile` → {encodedProfile (.mobileprovision bytes), filename, provisioningProfileId, name, status, type, distributionMethod, UUID, dateExpire, appIdId, isFreeProvisioningProfile} |
| `listApplicationGroups` | teamId | `applicationGroupList` |
| `addApplicationGroup` | teamId, name, identifier | `applicationGroup` |
| `assignApplicationGroupToAppId` | teamId, applicationGroups, appIdId | — |

### What Part 2 must hand to Part 3
1. App token for `xcode.auth`: GrandSlam `apptokens` call. Response field `et` decrypted with SRP session key using same AES-CBC scheme as `auth.py::decrypt_payload` (keys "extra data key:" / "extra data iv:"), yielding plist `{status-code: 200, t: {"com.apple.gs.xcode.auth": {token, duration, expiry}}}`. That `token` = `X-Apple-GS-Token`.
2. `adsid` from SPD dict → `X-Apple-I-Identity-Id` header.
- Token has duration/expiry; check before each call, re-fetch while SRP/SPD session alive in RAM. After process death: full re-login (no refresh token persisted).

### Order of operations
Part 2 session → get_app_token + adsid → listTeams (pick first; free accounts have one) → CertificateIdentity.retrieve (reuse-first, else CSR) → UDID (Part 1) → ensure_device_registered → register App IDs → App Group ensure+assign+feature flag → downloadTeamProvisioningProfile per App ID → parse+verify each .mobileprovision → hand cert+key+profiles to Part 4/5.
Device registration MUST precede profile download (profile embeds devices registered at that moment).

## 2. Certificate: CSR + private key (cryptography 3.4.8)
- **RSA 2048**, `rsa.generate_private_key(public_exponent=65537, key_size=2048)`.
- Serialize unencrypted PKCS#8 DER. This is the exact HANDOFF.md format (`kv.<sha256(exact_email_utf8)>/key = base64(PKCS8_DER)`). Email hashed as exact UTF-8, no trim/normalize/lowercase.
- Reuse-first: if key exists for this email, reuse it — never generate a second key for same account.
- CSR via `x509.CertificateSigningRequestBuilder`: Subject DN `C=US, ST=STATE, L=LOCAL, O=ORGNIZATION, CN=CN` (keep isideload's typo `ORGNIZATION` byte-identical; Apple ignores DN for dev certs). No extensions. Signature RSA-2048 SHA-256. Serialize PEM → `csrContent`.
- Issue flow (mirror cert_identity.rs retrieve/request_certificate):
  1. Find existing: `list_ios_certs(team)`, keep entries with certContent, `machineName == "Mirsa"`, machineId present. Parse certContent DER, compare cert's subject-public-key bytes to local private key's public key. Match → reuse, no CSR.
  2. Else submit: `submitDevelopmentCSR(team, csr_pem, machineName="Mirsa", machineId=<fresh upper UUID>)` → certRequestId.
  3. Fetch issued cert: `list_ios_certs` again, find `certificateId == certRequestId`. Its certContent is DER. Verify public key matches + not_valid_after in future. Store certificateId, serialNumber, machineId, machineName, cert DER.
  4. Retry up to 4 attempts. On DeveloperError(7460) → revocation path, then retry. Other error → fail.
  5. Revocation (7460 only): list certs with serialNumber; present to user (machine name + serial); revoke user-chosen serial(s) via `revokeDevelopmentCert`, then retry. **Never auto-revoke.**
- Free-account limits: profile/cert validity 7 days; 3 apps at once; 10 App IDs per rolling 7 days (registered IDs stay burnt even if app deleted; check `availableQuantity` before registering); cert quota via 7460.

## 3. UDID + profiles per bundle
- UDID from Part 1 (`DeviceSession.udid`, lockdown UniqueDeviceID). Device display name from lockdown DeviceName.
- `ensure_device_registered(team, name, udid)`: listDevices → if deviceNumber==udid done; else addDevice. Error 35 → treat as success. Other error → fail. UDID is 40-hex, verbatim.
- **Bundle IDs registered on Apple are NOT `com.alaa.mirsa`.** isideload rewrites: registered main App ID = `<bundle>.<teamId>` (e.g. com.alaa.mirsa.A1B2C3D4E5); extension = `<main>.<teamId><suffix>` (e.g. com.alaa.mirsa.A1B2C3D4E5.liveactivity). Part 4 MUST rewrite CFBundleIdentifier to team-suffixed values before signing. App Group id becomes `group.com.alaa.mirsa.<TEAMID>`.
- `register_app_ids`: listAppIds → compute missing → check availableQuantity → addAppId for each missing → listAppIds again → return AppId objects (with server appIdId).
- App ID display name: `normalize_app_names` — strip non-ASCII-alphanumeric; empty → "App".
- Extension bundle IDs come from the downloaded IPA itself (PlugIns/*.appex), NOT hardcoded. `source.py` BUNDLES stays main-only.
- App Group (BEFORE profile download): ensure_app_group(team, name, identifier="group.<main>.<teamId>") → listApplicationGroups else addApplicationGroup. For EVERY App ID: updateAppId with `{"APG3427HIY": true}`, then assignApplicationGroupToAppId.
- Profile per bundle: `downloadTeamProvisioningProfile(team, appId)` per App ID. No separate "create profile" for free accounts — Apple generates team provisioning profile on demand; includes all devices registered on team.
- **ReuseMain vs RegisterAll:** Mirsa Rust uses `ExtensionsBehavior::ReuseMain` (only main App ID registered; main profile + entitlements reused for every extension). Alternative RegisterAll registers App ID + separate profile per extension. Plan: implement both behind a flag, default ReuseMain for parity, RegisterAll available. Trade-off: RegisterAll burns 2 App IDs per install out of 10/week. Choice is ALAA's; code must not silently pick. (With ReuseMain the extension bundle ID is still rewritten to team-suffixed form, but no App ID created for it.)

## 4. .mobileprovision: CMS SignedData, parse + verify
- CMS SignedData DER, OID 1.2.840.113549.1.7.2; encapsulated content OID 1.2.840.113549.1.7.1 (data) = XML plist.
- Plist keys needed: AppIDName, ApplicationIdentifierPrefix, CreationDate, Platform, IsXcodeManaged, DeveloperCertificates (DER list), Entitlements (application-identifier, keychain-access-groups, com.apple.developer.team-identifier, application-groups, get-task-allow…), ExpirationDate, Name, ProvisionedDevices (UDIDs), TeamIdentifier, TeamName, TimeToLive, UUID, Version.
- cryptography 3.4.8: CAN `serialization.pkcs7.load_der_pkcs7_certificates` (since 3.1, extracts cert list only) + `x509.load_der_x509_certificate` + RSA verify. CANNOT extract encapsulated plist or verify CMS signature. No CMS API. asn1crypto absent — do not add.
- Therefore: hand-written minimal DER reader (tag+length+value; long-form; constructed vs primitive; explicit/implicit [0]; OID decoding). Walk fixed path ContentInfo → [0] → SignedData → contentInfo → [0] → OCTET STRING → plist bytes; collect certificates [0] + signerInfos. ~120–180 lines. Test against real Apple profiles.
- Parse+verify checklist (must): extract plist; ExpirationDate in future; TeamIdentifier[0]==team ID; ProvisionedDevices contains our UDID; Entitlements.application-identifier == `<teamId>.<team-suffixed bundle id>`; Entitlements contains expected application-groups; DeveloperCertificates[0] public key == our cert's public key. (should): messageDigest signed attr == hash(encapsulated content); RSA signature over DER-encoded signedAttrs (SET OF, re-tagged as SET); chain builds to pinned Apple roots (Apple WWDR G3 + Apple Root CA DER as base64 constants, never trust root from profile itself). OCSP/CRL out of scope.

## 5. Files
New: `devsession.py` (DeveloperSession: token, token_expiry, adsid, anisette callable; headers(); request(endpoint, body) POST XML plist, raise DeveloperError on resultCode!=0; get()), `provisioning.py` (Team, DevelopmentCertificate, AppId, Profile dataclasses; list_teams, list_development_certs, list_ios_certs, submit_development_csr, revoke_development_cert, retrieve_certificate, build_csr, load_or_create_private_key, list_devices, ensure_device_registered, list_app_ids, add_app_id, register_app_ids, ensure_app_group, assign_app_group, enable_app_group_feature, download_team_provisioning_profile, team_suffixed_bundle_id, normalize_app_name), `mobileprovision.py` (DerReader, MobileProvision, parse_mobileprovision, verify_mobileprovision, APPLE_WWDR_G3_DER_B64, APPLE_ROOT_CA_DER_B64).
Extend: `net.py` (add DEV_HOSTS={"developerservices2.apple.com"}), `source.py` (BUNDLES main-only; extensions from archive.inspect_ipa), `security.py` (decision needed: IDENTITY has no private-key field — persisting key needs reviewed schema change; default RAM-only), `api.py` (CAPABILITIES.steps.apple False→True; wire POST /api/apple; keep sign/refresh 501), `runtime.py` (remove/replace BLOCKERS entries Part 3 resolves; doctor reports apple capability), `__main__.py` (add `provision` command).
Tests: new `tests/test_provisioning.py` (DER walker vs recorded real profile fixture; CSR round-trip; envelope building; error mapping 7460/35; team_suffixed_bundle_id; normalize_app_name).

## 6. Hard limits
1. No CMS library on device — DER walker + signature check hand-written, proven against real profiles. Highest-risk code.
2. No asn1crypto — not installed; do not add (pinned set is only srp+six).
3. Undocumented Apple API — can change without notice; no fallback except a Mac with Xcode.
4. Free-account quotas are Apple policy (7-day, 3 apps, 10 App IDs/week, ~3 certs). No code can lift them; 7-day refresh loop (Part 5) mandatory.
5. No persistent session — SRP/SPD/app token RAM-only; after process death, full re-login.
6. No iOS Keychain access from a-Shell Python — private key reaches Mirsa Keychain only via approved handoff import.
7. No local revocation truth — only server-side listAllDevelopmentCerts / profile status.
8. Anisette is Part 2's dependency — if provider down, Part 3 cannot run.
9. Performance not a limit (RSA-2048 keygen + ~10KB profile parse trivial).

## 7. Security
- Private key: never leaves device, never logged, never in URL, never in state.json by default. StateStore schema has no private-key field — persisting needs explicit reviewed schema change approved by ALAA. Default RAM-only within one run. Cost: if run fails after CSR submitted but before handoff imported, key lost and cert orphaned; recovery revoke-by-serial + re-issue.
- Certificate DER re-downloadable via list_ios_certs; only SHA-256 fingerprint kept in StateStore.identity.certificate_sha256.
- Password: Part 2 only, RAM only. Part 3 never sees password.
- Tokens (xcode.auth + adsid): RAM-only in-run. StateStore permits gs_token/developer_token fields but persisting is ALAA's decision; recommendation do not persist in Part 3.
- Anisette CPD never logged; fresh per request.
- Revocation destructive by design: UI shows machine name + serial, requires explicit user confirmation; code refuses to revoke without user-chosen list.
- Verify before use: no profile/cert handed to Part 4 until §4 must-checks pass.
- Network: HTTPS only to developerservices2.apple.com; no redirects carrying auth; no secrets in query strings; bodies never logged.
- Handoff boundary unchanged: private key's only exit is approved transient MirsaHandoff.json serializer (handoff.py), which verifies key↔cert public-key equality. Part 3 must use SAME key object for CSR and handoff.

## Open decisions for ALAA (before implementation)
1. ReuseMain (default, Mirsa parity) vs RegisterAll (one profile per bundle incl. LiveActivity).
2. Private-key persistence — RAM-only (default, recommended) vs reviewed StateStore schema addition.
3. Token persistence — re-login on expiry (default) vs storing xcode.auth token in StateStore.
4. Revocation UX — prompt listing machine names + serials in wizard (confirm acceptable).

## Test plan
- Fixture: DER walker vs recorded real .mobileprovision; CSR round-trip; envelope bytes (exact keys, upper UUID); error mapping (7460→revoke, 35→success).
- Live (needs ALAA on device): full Part 3 run; listTeams returns personal team; cert reuse on second run (no second CSR); UDID in downloaded profile ProvisionedDevices; ExpirationDate ≈ +7 days.
