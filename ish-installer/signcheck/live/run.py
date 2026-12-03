"""Local iSH standalone test install. Never runs Apple authentication in CI."""
import getpass, hashlib, json, os, plistlib, re, subprocess, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "vendor"))
from mirsa_ashell.errors import BoundaryError
from mirsa_ashell import provisioning as p, sign
from mirsa_ashell.grandslam import AppleAccount, GrandSlam
from mirsa_ashell.anisette import RemoteV3AnisetteProvider, DirectoryKV, servers
from mirsa_ashell.devsession import DeveloperSession
from mirsa_ashell.security import StateStore
from mirsa_ashell.net import diagnostic_stage, error_summary
BASE = "com.alaa.mirsa.signcheck"
PROTECTED = {"com.alaa.mirsa", "com.alaa.mirsa.S72V3W2Y49", "app.mirsa.katvoice", "com.alaa.mirsa.setup"}

class NoRetryGrandSlam(GrandSlam):
    def plist_request(self, url, body, extra_headers=None, retries=0):
        return super().plist_request(url, body, extra_headers, retries=0)

class NoResyncProvider(RemoteV3AnisetteProvider):
    def resync(self, sim):
        raise BoundaryError("Apple requested anisette resync; stopped without another login")

def password_prompt(label):
    if not sys.stdin.isatty():
        raise BoundaryError("A local interactive iSH terminal is required")
    import warnings
    with warnings.catch_warnings():
        warnings.simplefilter("error", getpass.GetPassWarning)
        return getpass.getpass(label)

def login_once(account, password):
    # One initial SRP attempt. Only successful mandatory trusted-device 2FA
    # may continue the same transaction. No incorrect-code, auth-error,
    # rate-limit or anisette-resync retries.
    state = account.login_inner(password)
    if state.kind == "logged_in":
        return
    not_requested = state.kind == "needs_device_2fa_verification"
    if state.kind == "needs_device_2fa":
        state = account.send_trusted_device_2fa()
    if state.kind != "needs_device_2fa_verification":
        raise BoundaryError("Unsupported required verification; stopped without retries")
    print("إذا ما ظهر إشعار، فيك تدخل رمز من جهاز Apple موثوق إذا خيار إظهار الرمز متاح عندك. لا تعيد تسجيل الدخول.", flush=True)
    # 409 may mean Apple already pushed a code, not that it was delivered.
    # Offer exactly one explicit delivery request in that state, never a loop.
    code = password_prompt("أدخل رمز Apple الموجود عندك (مخفي)، أو Enter لطلب إشعار واحد " if
                           not_requested else "رمز التحقق من Apple (مخفي) ")
    if not code and not_requested:
        state = account.send_trusted_device_2fa()
        if state.kind != "needs_device_2fa_verification":
            raise BoundaryError("Unsupported verification response; stopped")
        code = password_prompt("طلبنا الإشعار مرة واحدة. أدخل رمز Apple من جهاز موثوق (مخفي) ")
    if not re.fullmatch(r"[0-9]{6}", code):
        raise BoundaryError("Invalid verification code; stopped")
    state = account.verify_trusted_device_2fa(code)
    code = None
    if state.kind != "needs_login":
        raise BoundaryError("Apple verification rejected; stopped")
    # GrandSlam requires completion after successful code validation.
    # This is the required 2FA continuation, never an error retry.
    state = account.login_inner(password)
    if state.kind != "logged_in":
        raise BoundaryError("Apple did not finish the verified login; stopped")

def certificate_once(session, team, key):
    from cryptography.hazmat.primitives import serialization
    pub = key.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
    def match(c):
        return c.cert_der and p._cert_public_key_bytes(c.cert_der) == pub
    for cert in p.list_development_certs(session, team):
        if match(cert):
            return cert
    request_id = p.submit_development_csr(session, team, p.build_csr(key))
    # Do not resubmit the CSR, revoke certificates, or retry quota errors.
    for cert in p.list_development_certs(session, team):
        if cert.certificate_id == request_id and match(cert):
            return cert
    raise BoundaryError("New certificate not available; stopped without retry or revocation")

def select_anisette_server(choices):
    # Catalog kind 2 identifies native Mac backends. Android ADI currently
    # fails Apple's finishMachineProvisioning. Never retry or rotate on error.
    for choice in choices:
        if choice.get("kind") == 2:
            return choice["url"]
    raise BoundaryError("No native Mac anisette service listed")


def allowed_bundle(bundle):
    return bool(re.fullmatch(re.escape(BASE) + r"\.[A-Z0-9]{10}", bundle)) and bundle not in PROTECTED

def private_write(path, data):
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())

def verify_payload():
    import zipfile
    with zipfile.ZipFile(ROOT / "testapp-unsigned.ipa") as z:
        names = set(z.namelist())
        if names != {"Payload/MirsaSigncheck.app/Info.plist", "Payload/MirsaSigncheck.app/MirsaSigncheck"}:
            raise BoundaryError("Unexpected standalone payload files")
        info = plistlib.loads(z.read("Payload/MirsaSigncheck.app/Info.plist"))
        if info.get("CFBundleIdentifier") != BASE or info.get("CFBundleExecutable") != "MirsaSigncheck":
            raise BoundaryError("Unexpected test app identity")
        if any(k in info for k in ("CFBundleURLTypes", "UIBackgroundModes", "NSExtension")):
            raise BoundaryError("Unexpected app capabilities")
        exe = z.read("Payload/MirsaSigncheck.app/MirsaSigncheck")
        if len(exe) < 32 or exe[:8] != bytes.fromhex("cffaedfe0c000001"):
            raise BoundaryError("Not an arm64 test executable")

def main():
    os.umask(0o077)
    pins = json.loads((ROOT / "vendor-pins.json").read_text())
    for entry in pins["files"]:
        if not entry["path"].startswith("vendor/"): continue
        path = ROOT / entry["path"]
        if hashlib.sha256(path.read_bytes()).hexdigest() != entry["sha256"]:
            raise BoundaryError("Vendored source hash mismatch")
    with diagnostic_stage("startup"):
        from mirsa_ashell.net import diagnostic_substage
        with diagnostic_substage("dependency-preflight"):
            from mirsa_ashell.auth import _srp
            _srp()
    verify_payload()
    if not sys.stdin.isatty():
        raise BoundaryError("Run inside your local interactive iSH terminal")
    private = Path.home() / ".mirsa" / "signcheck"
    store = StateStore(private)
    binary = ROOT / "mirsa-test-install-i386"
    with store.locked(), tempfile.TemporaryDirectory(prefix="run-", dir=private) as tmp:
        tmp = Path(tmp)
        device_info = tmp / "device.plist"
        print("عم أفحص اتصال الآيفون قبل تسجيل الدخول…", flush=True)
        with diagnostic_stage("device-connection"):
            subprocess.run([str(binary), "--test-info", str(device_info)], check=True)
        device = plistlib.loads(device_info.read_bytes())
        udid = device["udid"]
        if not isinstance(udid, str) or not re.fullmatch(r"[A-Fa-f0-9-]{20,64}", udid):
            raise BoundaryError("Invalid device identifier")
        marker = private / "apple-login-attempted"
        if marker.exists():
            raise BoundaryError("The approved Apple sign-in attempt was already used; no retry")
        with diagnostic_stage("anisette-catalog"):
            choices = servers()
        server = select_anisette_server(choices)
        print("خدمة إثبات خارجية " + server, flush=True)
        print("بتشوف عنوان الإنترنت وبيانات إثبات الجهاز فقط، مو كلمة السر أو التوكن أو رمز التحقق.", flush=True)
        if input("اضغط Enter للموافقة على الخدمة الخارجية والمتابعة، أو Ctrl+C للإلغاء ").strip():
            raise BoundaryError("No external-service consent")
        provider = NoResyncProvider(server, DirectoryKV(private / "anisette" / hashlib.sha256(server.encode("utf-8")).hexdigest()))
        with diagnostic_stage("anisette-client-info"):
            client_info = provider.get_client_info()
        gs = NoRetryGrandSlam(client_info=client_info.get("client_info", ""), user_agent=client_info.get("user_agent", ""))
        # Provision anisette before prompting for any account credentials.
        if not provider.state.is_provisioned():
            with diagnostic_stage("anisette-provisioning"):
                provider.provision(gs)
        with diagnostic_stage("anisette-headers"):
            provider.get_anisette_data()
        with diagnostic_stage("credentials-prompt"):
            email = input("Apple ID ").strip()
            if "@" not in email or len(email) > 254:
                raise BoundaryError("Invalid Apple ID")
            password = password_prompt("كلمة السر (مخفية) ")
            if not password:
                raise BoundaryError("Empty password")
            if input("محاولة تسجيل واحدة بحساب Apple وتثبيت التطبيق التجريبي فقط، بدون إعادة عند الخطأ. اضغط Enter للموافقة أو Ctrl+C للإلغاء ").strip():
                raise BoundaryError("No sign-in consent")
        private_write(marker, b"One approved local sign-in attempt consumed. Do not retry without new approval.\n")
        account = AppleAccount(email, provider, gs)
        try:
            print("عم سجّل الدخول مرة واحدة…", flush=True)
            with diagnostic_stage("apple-account-auth"):
                login_once(account, password)
            with diagnostic_stage("apple-account-token"):
                token = account.get_app_token()
            with diagnostic_stage("developer-provisioning"):
                session = DeveloperSession(provider.get_anisette_data, token.token, account.spd["adsid"])
                teams = p.list_teams(session)
                if len(teams) != 1:
                    raise BoundaryError("Cannot safely choose one signing team")
                team = teams[0]
                bundle = p.team_suffixed_bundle_id(BASE, team.team_id)
                if not allowed_bundle(bundle):
                    raise BoundaryError("Unexpected standalone bundle identity")
                key_file = private / "signing-key.der"
                if key_file.exists():
                    if key_file.is_symlink() or key_file.stat().st_mode & 0o077:
                        raise BoundaryError("Unsafe signing key storage")
                    key = p.load_private_key(key_file.read_bytes())
                else:
                    key = p.generate_private_key()
                    private_write(key_file, p.private_key_to_der(key))
                print("عم جهّز شهادة وملف توقيع للتطبيق التجريبي فقط، بدون إلغاء أي شهادة…", flush=True)
                cert = certificate_once(session, team, key)
                p.ensure_device_registered(session, team, "Mirsa Signcheck iPhone", udid)
                app_ids = p.register_app_ids(session, team, {bundle: "Mirsa Signcheck Test"})
                profile = p.download_team_provisioning_profile(session, team, app_ids[bundle])
            with diagnostic_stage("local-signing"):
                profiles = {bundle: profile.encoded_profile}
                identity = sign.SigningIdentity(p.private_key_to_der(key), cert.cert_der)
                sign.validate_profile(profile.encoded_profile, cert.cert_der, udid, team.team_id, bundle)
                signed, report = sign.sign_ipa(ROOT / "testapp-unsigned.ipa", identity, profiles, team.team_id, udid, tmp / "signed")
                if report.get("bundle_id") != bundle:
                    raise BoundaryError("Signed bundle mismatch")
                sign.verify_signed_ipa(signed, bundle, identity, profiles)
                # Private local session and key, never in the test app or uploaded.
                # Future real Mirsa handoff uses the approved Setup schema.
                session_file = private / "session-for-mirsa.plist"
                if session_file.exists():
                    raise BoundaryError("Refuse replacing existing session")
                private_write(session_file, plistlib.dumps({"email": email, "spd": account.spd,
                    "certificate": cert.cert_der, "team": team.team_id, "bundle": bundle}))
            print("نجح فحص التوقيع. عم ثبّت التطبيق المستقل…", flush=True)
            with diagnostic_stage("device-install"):
                subprocess.run([str(binary), "--install-test", str(signed), bundle], check=True)
            print("خلص التثبيت. التطبيق فحص توقيع فقط، بيسكّر فور فتحه. بيانات حسابك مو داخله.", flush=True)
        finally:
            password = None
            account.drop()

if __name__ == "__main__":
    try:
        main()
    except (Exception, KeyboardInterrupt) as exc:
        # Never reflect upstream HTTP bodies, passwords, tokens, account or UDID.
        print("توقفت العملية بدون إعادة تسجيل دخول. لم يتم إلغاء أي شهادة أو حذف أي تطبيق.", file=sys.stderr)
        print("مرحلة الخطأ " + error_summary(exc), file=sys.stderr)
        sys.exit(1)
