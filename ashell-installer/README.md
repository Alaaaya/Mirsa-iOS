# Mirsa original a-Shell preparation source

**Status: NOT a complete installer. No successful Apple login, pairing, signing,
installation or automatic self-refresh is claimed.** No code was copied from
unlicensed siboot. Branch-only push is authorized. No release, merge or production change is authorized.
The requested target is **Mirsa directly only**, never Mirsa Setup or an arbitrary
IPA. The bootstrap currently installs only this diagnostic/preparation wizard,
NOT Mirsa itself.

النسخة الحالية للتحضير والاختبار، مو مثبّت شغّال بالكامل. التنزيل والتحقق وواجهة
المتصفح المحلي موجودين فعلًا، بس ربط الجهاز والتوقيع والتثبيت بعدهم مو منفّذين.
ما رح نطلب كلمة سر أو رمز قبل ما يكون المسار الحقيقي جاهز.

## Implemented and tested

Original pure-Python modules implement a private atomic state store, immutable
refresh identity metadata, HTTPS allowlists, SHA256+size-pinned stable Mirsa
source download, hostile ZIP checks, original offline GrandSlam SRP exchange
core with M2 verification before decryption, explicit third-party anisette
consent helpers, native-module doctor, and a real authenticated loopback API.
SRP arithmetic comes from pinned maintained MIT `srp` pure-Python backend;
AES/RSA/parsing use a-Shell's bundled native cryptography, NOT custom crypto.

Existing Setup handoff has been traced through actual current Swift and the
exact checksummed current Rust dependency. The serializer produces the original
`MirsaHandoff.json` and `MirsaHandoff-pairing.plist` format. Explicit approval now
allows original email+password handoff for Mirsa Keychain renewal, but ONLY inside
a private transient install workspace. Success, exceptions and cancellation
remove temporary app/handoff/IPA copies. No password in installer state, release,
logs, telemetry, clipboard, public URL or third-party request. No real account
secrets were used. Read `HANDOFF.md` for exact names, email hashing, PKCS#8,
anisette plist, lifecycle and residual plaintext-in-installed-bundle risk.

**Part 1 — device layer (implemented, unit-tested, NOT device-verified).**
Original pure-Python modules implement the full device path: XPC object
codec + 24-byte message wrapper, a minimal HTTP/2 transport, the RemoteXPC
handshake (root/reply channels, device handshake), RPPairing (TLV8, OPACK,
pairing-file plist, pair-verify with X25519 + HKDF-SHA512 + ChaCha20Poly1305
+ Ed25519, fresh SRP-6a/SHA-512/3072-bit pair with PIN, encrypted RPCs,
createListener tunnel), RSD handshake (service list), lockdown
(GetValue / StartService / RSDCheckin), AFC upload (FileOpen / Write /
FileClose) and installation_proxy (Install, waits for `Complete`).
Grounded in the public `idevice` 0.1.63 crate — read to learn the wire
formats, written from scratch here; no code copied. 21 offline tests in
`tests/test_device.py` pass (OPACK pinned byte-for-byte to the reference
vector). CLI: `mirsa pair` and `mirsa install-device` (device IP + pairing
port + pairing file + .ipa). Nothing here is verified on a real iPhone yet.

The Arabic/English wizard opens via a-Shell's public `internalbrowser` command
using in-process `ios_system`. It removes its fragment session token immediately,
uses Bearer auth on all API calls, never uses browser storage, and exposes no
password/pairing form while device stages are unavailable. The checklist covers
Developer Mode, LocalDevVPN over Wi-Fi, Local Network access and foreground
execution. Version, persistent `mirsa`, `refresh`, Return, `quit` and safe `log`
commands exist. `refresh` honestly refuses before any network/login.
Picture in Picture is **unavailable**, not a fake keepalive.

## Exact remaining blockers

No compatible end-to-end adapter exists yet for per-device anisette v3
provisioning/resync, trusted-device/SMS 2FA, Apple developer-token derivation,
and free-team certificates, UDID/App ID/profile provisioning. The device
layer (authenticated RPPairing, RemoteXPC tunnel, AFC upload,
installation_proxy `Complete` receipt) is now implemented and unit-tested
(Part 1), but NOT verified on a real device — that verification is still
outstanding. These are missing implementation, NOT proof that iOS pairing
is impossible. Alaa has already confirmed original siboot pairing on
iOS 27.0.1; this branch has not reproduced it and does not inherit its
code or success.

No audited signer adapter is enabled. Investigated `ipasign 1.0` MIT, pure Python
wheel, but it requires native `cryptography>=50.0.1`. a-Shell source explicitly
bundles native cryptography frameworks, yet actual installed version/imports
need `mirsa doctor` on the phone. A pip wheel cannot supply missing iOS native
extensions. `ipasign 1.0` also parses profiles without Apple trust-chain
validation, holds Mach-O/archive data in memory, has weak bundle matching and
requires independent per-extension profile/entitlement and memory validation.
Current `pymobiledevice3` is GPL-3.0-or-later and unconditionally imports native
qh3/pytun-pmd3 paths even for TCP tunnel code; blindly pip-installing it in a-Shell
is not a demonstrated solution. It was researched, not bundled or copied.

Live public Mirsa 2.9.6 includes `com.alaa.mirsa.liveactivity`. Download inventory
allows nested bundles only in **download-only inspection**; signing mode refuses
them until separate legitimate profiles/signing are implemented. Merely receiving
a download, socket, SRP proof or HTTP 200 is never called an installed app.

## Local development

Use Python 3.10+ and install the pinned pure dependency with
`python3 -m pip install --only-binary=:all: --no-deps --require-hashes -r requirements-pure.txt`.
The target must already provide native cryptography. On a development Linux host
use an isolated venv with a maintained cryptography build for offline fixtures.

From this directory run

```
python3 -m mirsa_ashell doctor
python3 -m mirsa_ashell wizard --lang ar
python3 -m mirsa_ashell refresh --lang en
python3 -m unittest discover -s tests -v
node web-tests/api.test.js
```

The wizard server binds only `127.0.0.1` on an OS-random port, dies on quit and
is intentionally not a background service. No production server/init changes.
On Linux `internalbrowser` is absent; do not paste the secret session URL into
logs or external browsers. Tests launch their own loopback browser session.

Optional development-only Chromium test uses Playwright, not a runtime dependency

```
PYTHONPATH=.:tests python3 tests/browser_smoke.py
```

## Packaging, not publication

Branch-only payload/bootstrap publication is explicitly authorized. No GitHub
Release, merge or production deployment is authorized.

`tools/build-release.py` creates a reproducible ZIP with source, web assets,
license documents and checksum-pinned **pure** SRP wheel contents. No cryptography
binary, Apple credential, pairing file, IPA or device state is packaged.
The generated `install.sh` verifies the whole ZIP SHA256 before private extraction,
refuses another program's `mirsa` launcher and preserves existing state/identity.
It creates `~/Documents/bin/mirsa` and a private app directory. No ELF/WASM.

The checked-in `install.sh` points at an immutable raw GitHub payload commit and
pins that ZIP's SHA256. The ZIP and bootstrap are separate commits to avoid a
self-referential digest. The verified final command is reported with the bootstrap
commit; it installs **only this diagnostic wizard**, not a working Mirsa installer.
After bootstrap, run `mirsa` (or `~/Documents/bin/mirsa` if PATH needs reloading).
Do not ask anyone to test sign/install/refresh while those paths are absent.

The bootstrap itself relies on trusted HTTPS hosting; ZIP pinning does not
protect against a compromised bootstrap script. There has been no target-device
bootstrap test yet, only isolated Linux fixture and live-hosting verification.
