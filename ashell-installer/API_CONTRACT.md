# Mirsa local wizard contract v1

Backend owns `mirsa_ashell/api.py`. Static frontend lives in `web/`. Only Mirsa
`com.alaa.mirsa` is in scope. No Setup, custom IPA installation or nightly release
is enabled. No device stage may be simulated. This is a preparation build, NOT a
working phone installer.

## One-button install (v0.2.0, calm-luxe wizard)

The main screen has only Apple ID, password, one consent and Install.
After that the wizard runs itself in order (download, Apple login, 2FA
modal if needed, certificate, sign, install, Setup) with a real progress
bar from `state.stages` + `state.progress_pct` (six stages: download,
apple, provision, sign, install, setup).

- Pairing is automatic: `POST /api/device` with `{}` discovers the
  pairing port (last working port from `device.json`, then the ports
  mDNS advertises for `_remotepairing._tcp`); the pairing file is found
  in the private dir or `~/.mirsa-installer/`. The working address is
  remembered in the session, so Install needs no host/port. The
  advanced panel may still override host, port, bundle, anisette
  server and device name.
- UDID + device model + real iOS version fill themselves from the
  device (lockdown); the bundle id is fixed `com.alaa.mirsa`.
- The Apple password is held in RAM only, for this wizard session,
  from login until the install run ends (or abort); the Sign step uses
  it without asking twice. The single main-screen consent is the
  handoff approval for both Sign and Install.
- The page never renders a null value: every dynamic value goes
  through a fallback, and `install_result`/`sign_result` bundle ids
  default to `com.alaa.mirsa`.

## Session and HTTP

Bind **127.0.0.1 only**, OS-selected random port. Session expires after 30 minutes.
Launcher opens `http://127.0.0.1:PORT/#token=RANDOM_SESSION_TOKEN` using a-Shell's
public `internalbrowser` command through `ios_system`. No external executable or
WASM is used. On load, `api.js` reads the fragment into memory and immediately
removes it with `history.replaceState`. Never save/copy/log the token.

All `/api/*` requests, including GET, send `Authorization: Bearer TOKEN`.
Every request has an exact expected Host. Any supplied Origin must equal this
server origin. POST also requires that exact Origin, JSON Content-Type and at most
16384 bytes. No CORS, cookies or anonymous CSRF token endpoint. A random website
or another app guessing the port must not read state or submit credentials.
Static resources have no-cache, restrictive CSP and no-referrer headers.
HTTP bodies, request paths, tokens, pairing codes and account values are NEVER
logged. Diagnostics are fixed, allowlisted event codes only.

## Routes

`GET /api/state` returns `{ok:true, version, lang:"ar", stage:"blocked", message,
capabilities:{apps:[{id:"mirsa",name:"Mirsa",available:true}],
channels:{stable:true,nightly:false}, steps:{pairing:true,device:true,apple:false,
download:true,sign:false,install:true,refresh:false},pip:false,
automatic_handoff:false},steps:{pairing:"todo",device:"todo",apple:"todo",
download:"todo",sign:"todo",install:"todo"},blockers:[...],device_verified:false}`.
`available` means a catalog selection only, never installed/signed readiness.
`download:true` means a real SHA256-pinned public catalog download is implemented.
`pairing/device/install:true` means the Part 1 device modules are implemented
and unit-tested — NOT device-verified; the wizard POST endpoints for them are
not wired yet, and the full flow stays blocked until Apple auth + signing land.

`GET /api/progress` returns `{ok:true,step:null,progress:null,message}`.
`GET /api/logs` returns `{ok:true,events:[{code,time}]}`. No arbitrary log strings.
`GET /api/capabilities` returns the same capabilities object.
`GET /api/pairing-code` returns `{ok:true,available:false,code:null}`. No pairing
code exists until a real authenticated pairing adapter exists. A future code may
appear only in this authenticated route and the local terminal, not logs.

`POST /api/download` with `{app:"mirsa",channel:"stable"}` fetches the fixed
public feed and selected IPA into private state directory, checks exact size and
SHA256, inspects archive identity. Returns `{ok:true,verified_download:true,
bundle:"com.alaa.mirsa",version,sha256}` only after all checks. No device or
installation completion is implied. It can be retried; previous own download is
removed only once replacement verifies. No local filename is exposed.

`POST /api/pairing`, `/api/device`, `/api/apple`, `/api/sign`, `/api/install`,
`/api/refresh`, `/api/handoff` return HTTP 501 with `{ok:false,error:{code:
"not_implemented",message,message_ar}}` BEFORE parsing or accepting a body.
Frontend MUST NOT render enabled password, pairing-code or 2FA fields while
corresponding capability is false. No auth is attempted by this preparation UI.
No production system changes and no Apple requests occur in tests.

Unknown routes return 404, bad auth 401, rejected Origin/Host 403, payload/media
errors 400/413/415. Frontend chooses `message_ar` for Arabic errors and uses text
nodes rather than HTML. The wizard must prominently show blocked stages, not
leave a user typing into a dead authentication flow.

## Handoff

Exact existing legacy format documented in `HANDOFF.md`, implemented as a pure,
in-memory serializer and tested with synthetic credentials. No new URL scheme or
import path. No real secrets are written into IPA, shared URLs, HTTP responses,
clipboard or logs. The existing mechanism embeds plaintext credentials in the
IPA. Alaa explicitly approved this exact transient password handoff, with cleanup
on success/failure/cancel and no password in persistent installer state. A real
signed/install adapter is still required before the approved path can run.
