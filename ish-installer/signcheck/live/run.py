"""Local iSH guarded Mirsa update (legacy standalone path is test-only). Never runs Apple authentication in CI."""
import sys
if sys.version_info < (3, 9):
    raise SystemExit("Python 3.9 or newer required. Stopped before any connection or sign-in.")

import getpass, hashlib, json, os, plistlib, re, ssl, subprocess, tempfile, time
from urllib.error import HTTPError, URLError
from pathlib import Path
ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "vendor"))
from mirsa_ashell.errors import BoundaryError, AppleStatusError, signing_refusal
from mirsa_ashell.install_diagnostics import InstallError, from_stderr
from mirsa_ashell import provisioning as p, sign
from mirsa_ashell.grandslam import AppleAccount, GrandSlam
from mirsa_ashell.anisette import RemoteV3AnisetteProvider, DirectoryKV, servers
from mirsa_ashell.devsession import DeveloperSession
from mirsa_ashell.security import StateStore
from mirsa_ashell.net import diagnostic_stage, diagnostic_substage, error_summary
UPDATE_MODE=False
SETUP_MODE=False
BASE = "com.alaa.mirsa.signcheck"
PROTECTED = {"com.alaa.mirsa", "app.mirsa.katvoice", "com.alaa.mirsa.setup"}

class NoRetryGrandSlam(GrandSlam):
    def plist_request(self, url, body, extra_headers=None, retries=0):
        return super().plist_request(url, body, extra_headers, retries=0)

class NoResyncProvider(RemoteV3AnisetteProvider):
    def resync(self, sim):
        raise BoundaryError("Apple requested anisette resync; stopped without another login")

from mirsa_tui import Prompt, secret_prompt, sign_in as credential_form, text_prompt as choice_prompt
from mirsa_progress import progress

# Certificate revocation screens cancel without revoking when unanswered.
CERT_PROMPT_TIMEOUT = 180

def timed_choice_prompt(prompt):
    from mirsa_tui import text_prompt as tui_prompt
    if choice_prompt is tui_prompt:
        return choice_prompt(prompt, timeout=CERT_PROMPT_TIMEOUT)
    return choice_prompt(prompt)  # offline test adapters

def password_prompt(label):
    if not sys.stdin.isatty():
        raise BoundaryError("A local interactive iSH terminal is required")
    return secret_prompt(label)

MAX_DELIVERIES = 4
DELIVERY_COOLDOWN = 30.0
MAX_LOCAL_ACTIONS = 24

class DeliveryBudget:
    """Shared across push/SMS switching, never sleeps or retries a request."""
    def __init__(self):
        self.count = 0
        self.last = None

    def remaining(self):
        if self.last is None:
            return 0
        return max(0, int(DELIVERY_COOLDOWN - (time.monotonic() - self.last) + .999))

    def reserve(self):
        if self.count >= MAX_DELIVERIES:
            raise BoundaryError("Delivery limit reached; stopped without another request")
        if self.remaining():
            return False
        self.count += 1
        self.last = time.monotonic()
        return True


def select_sms_number(account):
    numbers = account.get_trusted_numbers()
    if not numbers:
        raise BoundaryError("No trusted SMS number available")
    prompt = Prompt("Choose a trusted Apple phone", kind="choice",
                    options=tuple(("SMS " + n["masked_number"].replace("••••", "****"), str(i))
                                  for i, n in enumerate(numbers, 1)))
    choice = choice_prompt(prompt).strip()
    if len(numbers) == 1 and not choice:
        choice = "1"  # Offline legacy adapter, never the actual UI default.
    if not re.fullmatch(r"[0-9]{1,2}", choice) or not 1 <= int(choice) <= len(numbers):
        raise BoundaryError("Trusted SMS number not selected")
    return numbers[int(choice) - 1]["id"]


def request_push(account):
    try:
        state = account.send_trusted_device_2fa()
        if state.kind != "needs_device_2fa_verification":
            raise BoundaryError("Unsupported verification response; stopped")
        return "Push requested. Delivery is not confirmed."
    except (HTTPError, URLError, TimeoutError, ConnectionError, BoundaryError) as exc:
        if isinstance(exc, AppleStatusError):
            raise
        if isinstance(exc, HTTPError):
            if exc.code in (401, 403, 429) or getattr(exc, "apple_ec", 0):
                raise
        elif isinstance(exc, URLError):
            if isinstance(exc.reason, ssl.SSLError):
                raise
        elif isinstance(exc, BoundaryError):
            if getattr(exc, "safe_reason", None) != "twofactor-request-status":
                raise
        return "Push not confirmed. Enter a code or choose SMS."


def login_once(account, password):
    # Exactly one initial SRP and one successful-2FA continuation. Delivery
    # requests require focused actions, then a separate confirmation screen.
    state = account.login_inner(password)
    if state.kind == "logged_in":
        return
    if state.kind not in {"needs_device_2fa", "needs_device_2fa_verification", "needs_sms_2fa"}:
        raise BoundaryError("Unsupported required verification; stopped without retries")
    progress("Stay in iSH with the screen awake. Delivery is not guaranteed.")
    sms_only = state.kind == "needs_sms_2fa"
    options = (("Send SMS", "2"), ("I have a code", "1")) if sms_only else (
        ("Send push", ""), ("Send SMS", "2"), ("I have a code", "1"))
    choice = password_prompt(Prompt("Choose verification method", kind="choice", options=options))
    budget = DeliveryBudget()
    channel, number_id = "push", None
    message = "Enter a code from your trusted Apple device."
    if choice == "2" or (not choice and sms_only):
        action = "sms"
    elif not choice:
        action = "push"
    elif choice == "1":
        action = None
    elif re.fullmatch(r"[0-9]{6}", choice):
        action = None
    else:
        raise BoundaryError("Verification choice cancelled or invalid; stopped")
    direct_code = choice if re.fullmatch(r"[0-9]{6}", choice) else None
    for _ in range(MAX_LOCAL_ACTIONS):
        if action:
            if budget.count >= MAX_DELIVERIES:
                message = "Delivery limit reached. Enter a code or cancel."
            elif budget.remaining():
                message = "Wait %ss before requesting another code." % budget.remaining()
            else:
                # Initial method choice is already deliberate. Later deliveries
                # use a cancel-first confirmation, never repeated Enter resend.
                if budget.count:
                    confirm = choice_prompt(Prompt("Request another code? Delivery is not guaranteed.", kind="choice",
                        options=(("Back to code", "back"), ("Confirm " + action, "send"))))
                    if confirm not in ("back", "send"):
                        raise BoundaryError("Unexpected delivery confirmation")
                    if confirm == "back":
                        action = None
                if action:
                    if action == "sms" and number_id is None:
                        number_id = select_sms_number(account)
                    if not budget.reserve():
                        raise BoundaryError("Delivery cooldown changed; no request sent")
                    if action == "sms":
                        state = account.send_sms_2fa(number_id)
                        if state.kind != "needs_sms_2fa_verification" or state.selected_number_id != number_id:
                            raise BoundaryError("Unexpected SMS challenge; stopped")
                        channel = "sms"
                        message = "SMS requested. Delivery is not confirmed."
                    else:
                        message = request_push(account)
                        channel = "push"
            action = None
        remaining = budget.remaining()
        actions = []
        if budget.count < MAX_DELIVERIES:
            if not sms_only:
                actions.append(("Push again" if channel == "push" else "Switch to push", "push"))
            actions.append(("Resend SMS" if channel == "sms" else "Send SMS", "2"))
        status = message + (" Wait %ss to resend." % remaining if remaining else "")
        code = direct_code or password_prompt(Prompt(status, options=tuple(actions), sms_fallback=channel == "push"))
        direct_code = None
        if code in ("2", "push"):
            action = "sms" if code == "2" else "push"
            continue
        if not isinstance(code, str) or not re.fullmatch(r"[0-9]{6}", code):
            raise BoundaryError("Invalid verification code; stopped")
        state = (account.verify_sms_2fa(code, number_id) if channel == "sms"
                 else account.verify_trusted_device_2fa(code))
        code = None
        if state.kind != "needs_login":
            raise BoundaryError("Apple verification rejected; stopped")
        state = account.login_inner(password)
        if state.kind != "logged_in":
            raise BoundaryError("Apple did not finish the verified login; stopped")
        return
    raise BoundaryError("Local action limit reached; stopped without another request")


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

SESSION_PREFLIGHT_NOTE = "Earlier private session handoff will be replaced after signing."

def session_handoff_preflight(session_file):
    # Diagnostic only. Never delete previous state before the new handoff is complete.
    with diagnostic_substage("signing-preflight"):
        if os.path.lexists(str(session_file)):
            progress(SESSION_PREFLIGHT_NOTE)
            return True
    return False

def write_session_handoff(session_file, encode):
    with diagnostic_substage("signing-session-write"):
        # Encode first and replace one exact private file atomically. Never follow
        # a stale symlink or truncate the previous session on an encoding failure.
        data = encode()
        if session_file.is_symlink():
            raise BoundaryError("Unsafe session handoff path")
        fd, name = tempfile.mkstemp(prefix=".session-", dir=str(session_file.parent))
        try:
            with os.fdopen(fd, "wb") as output:
                os.fchmod(output.fileno(), 0o600)
                output.write(data)
                output.flush()
                os.fsync(output.fileno())
            os.replace(name, str(session_file))
        finally:
            if os.path.lexists(name):
                os.unlink(name)


def setup_session_handoff(email, spd, token, team, bundle, certificate, now=None):
    from mirsa_ashell import update
    if (not isinstance(email,str) or "@" not in email or len(email)>254
            or type(spd) is not dict or not isinstance(token,str) or not token
            or not update.valid_team(team) or not update.candidate(bundle,'setup')
            or not isinstance(certificate,bytes)):
        raise BoundaryError("Invalid private Setup session")
    # Only the GrandSlam session fields required to resume authentication.
    # Neither raw upstream objects nor any password-shaped field are copied.
    session_spd = {k:spd[k] for k in ("adsid","GsIdmsToken","sk","c")
                   if k in spd and isinstance(spd[k],(str,bytes,int))}
    if not all(k in session_spd for k in ("adsid","GsIdmsToken","sk","c")):
        raise BoundaryError("Incomplete private Setup session")
    created = int(time.time() if now is None else now)
    return {"schema":1, "recipient_bundle":bundle, "created_at":created,
            "expires_at":created+3600,
            "apple_session":{"email":email,"spd":session_spd,"token":token,
                             "team":team,"certificate":certificate}}

def selected_input():
    return ROOT / ("mirsa-setup-unsigned.ipa" if SETUP_MODE else "mirsa-update-unsigned.ipa")

def verify_selected_payload():
    if not SETUP_MODE:
        verify_payload()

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

def device_command(args):
    # Native helper output is captured and translated to fixed English. Buffer
    # only this fixed local helper's output; its protocol and arguments stay the
    # same. Never relay arbitrary native errors or raw server responses.
    try:
        result = subprocess.run(args, check=True, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, text=True, encoding="utf-8", errors="replace", timeout=510)
    except subprocess.CalledProcessError as exc:
        if len(args)>1 and args[1] in ('--install-test','--install-mirsa-update','--mirsa-update-info','--install-mirsa-setup','--mirsa-setup-info'):
            error=from_stderr(exc.stderr)
            if args[1] in ('--mirsa-update-info','--mirsa-setup-info'):error._mirsa_stage='device-connection'
            raise error from None
        raise
    except subprocess.TimeoutExpired:
        if len(args)>1 and args[1] in ('--install-test','--install-mirsa-update','--mirsa-update-info','--install-mirsa-setup','--mirsa-setup-info'):
            error=InstallError('install-total','TimeoutError')
            if args[1] in ('--mirsa-update-info','--mirsa-setup-info'):error._mirsa_stage='device-connection'
            raise error from None
        raise
    # Native success text has a fixed grammar. Drop unknown output rather than
    # accidentally displaying a future upstream payload/traceback/credential.
    native = "\n".join(value for value in (getattr(result,"stdout",""),getattr(result,"stderr","")) if isinstance(value,str))
    if isinstance(native, str):
        for line in native.splitlines():
            if line=='MIRSA_PREFLIGHT_WARN_V1 reason=identity-policy-relaxed component=main team=unavailable':
                progress('Installed signing metadata is advisory. Continuing without identity rejection; iOS decides compatibility. No uninstall or retry.')
            elif line in _DEVICE_PROGRESS:
                progress(_DEVICE_PROGRESS[line])
            else:
                for label, english in _DEVICE_LABELS.items():
                    prefix = label + "  "
                    if line.startswith(prefix):
                        progress(english)
                        progress(line[len(prefix):][:120])
                        break

# Exact native phrases are input matching only, never displayed as labels.
_DEVICE_PROGRESS = {
    "MIRSA_INSTALL_WARN_V1 reason=post-install-cleanup": "Installed successfully. Temporary staging cleanup was not needed or could not complete.",
    "MIRSA_SETUP_INSTALL_V1 status=installed-only handoff=unavailable": "Setup is installed. Secure session handoff is unavailable; no session or pairing secrets were transferred.",
    "Installing verified Mirsa update. No uninstall; iOS decides compatibility.": "Installing the verified Mirsa update. No uninstall.",
    "Mirsa installation completed and identity was found. Device launch is not tested.": "Mirsa installation completed. Device launch is not tested.",
    "مرسى، اختبار اتصال فقط": "Mirsa connection check only",
    "ملف الاقتران موجود. عم أبحث عن نفس الآيفون…": "Pairing found. Looking for the same iPhone...",
    "الآيفون قَبِل مفتاح الاقتران المحفوظ. عم أفتح قناة مؤقتة للقراءة…": "Pairing key accepted. Opening a temporary read-only channel...",
    "نجح الاتصال بالآيفون نفسه عبر القناة المشفّرة.": "Connected to the same iPhone over the encrypted channel.",
    "قرأت معلومات الجهاز فقط. ما ثبّتت شي وما غيّرت ملف الاقتران.": "Device info read. No install or pairing change.",
    "عم ثبّت التطبيق التجريبي فقط…": "Installing the test app only...",
    "تم تأكيد تثبيت Mirsa Signcheck Test. مرسى ما تغيّر.": "Mirsa Signcheck Test installed. Mirsa is unchanged.",
}
_DEVICE_LABELS = {"الجهاز": "Device", "الموديل": "Model", "إصدار النظام": "OS version",
                  "إصدار البناء": "Build version", "نوع الجهاز": "Device type"}



def update_snapshot_plan(device):
    from mirsa_ashell import update
    try:
        return update.plan(device)
    except BoundaryError as exc:
        reasons={'invalid-snapshot':'metadata-dictionary','missing-device-identifier':'device-binding',
                 'missing-app-catalog':'metadata-dictionary','incomplete-app-catalog':'catalog-incomplete',
                 'ambiguous-installed-app':'candidate-count','unexpected-installed-app':'candidate-identity',
                 'missing-component':'metadata-dictionary'}
        error=InstallError('install-preflight','IsolationError')
        error._mirsa_stage='device-connection'
        error.preflight=(reasons.get(getattr(exc,'update_reason',None),'validation-internal'),'catalog','unavailable')
        raise error from None

def main():
    os.umask(0o077)
    pins = json.loads((ROOT / "vendor-pins.json").read_text())
    for entry in pins["files"]:
        if not entry["path"].startswith("vendor/") and entry["path"] not in ("mirsa-test-install-i386", "mirsa_tui.py", "mirsa_progress.py"): continue
        if Path(entry["path"]).is_absolute() or ".." in Path(entry["path"]).parts:
            raise BoundaryError("Invalid pinned payload path")
        path = ROOT / entry["path"]
        if hashlib.sha256(path.read_bytes()).hexdigest() != entry["sha256"]:
            raise BoundaryError("Vendored source hash mismatch")
    with diagnostic_stage("startup"):
        from mirsa_ashell.net import diagnostic_substage
        with diagnostic_substage("dependency-preflight"):
            from mirsa_ashell.auth import _srp
            _srp()
    verify_selected_payload()
    if not sys.stdin.isatty():
        raise BoundaryError("Run inside your local interactive iSH terminal")
    private = Path.home() / ".mirsa" / "signcheck"
    store = StateStore(private)
    binary = ROOT / "mirsa-test-install-i386"
    with store.locked(), tempfile.TemporaryDirectory(prefix="run-", dir=private) as tmp:
        tmp = Path(tmp)
        device_info = tmp / "device.plist"
        progress("Connect Wi-Fi and enable LocalDevVPN. Keep iSH open.\nChecking secure pairing before sign-in.")
        update_plan=None
        if UPDATE_MODE:
            from mirsa_ashell import update
            with diagnostic_stage('startup'), diagnostic_substage('update-input'):
                update.verify_input(selected_input(),'setup' if SETUP_MODE else 'mirsa')
        with diagnostic_stage("device-connection"):
            device_command([str(binary), ("--mirsa-setup-info" if SETUP_MODE else "--mirsa-update-info") if UPDATE_MODE else "--test-info", str(device_info)])
        with diagnostic_stage('device-metadata'):
            with diagnostic_substage('device-snapshot-read'):
                # Bound the local helper output before parsing. Never print it.
                if device_info.is_symlink() or device_info.stat().st_size>1024*1024:
                    raise BoundaryError('Invalid private device metadata file')
                device = plistlib.loads(device_info.read_bytes())
            if UPDATE_MODE:
                if SETUP_MODE:
                    if device.get('target_kind')!='setup':
                        raise BoundaryError('Setup snapshot target mismatch')
                elif device.get('target_kind','mirsa')!='mirsa':
                    raise BoundaryError('Mirsa snapshot target mismatch')
                update_plan=update_snapshot_plan(device)  # Select one usable target before any account submission; installed identity hints do not gate signing.
                progress('One installed Mirsa selected. Installed identity differences are warnings only. iOS decides whether the update is allowed. No uninstall.' if update_plan['mode']=='update' else 'No installed Mirsa found in the complete catalog. Fresh identity will use the selected account team.')
            with diagnostic_substage('device-identifier'):
                udid = device['udid']
                if not isinstance(udid, str) or not re.fullmatch(r"[A-Fa-f0-9-]{20,64}", udid):
                    raise BoundaryError("Invalid device identifier")
        marker = private / "apple-login-attempted"
        if marker.exists():
            raise BoundaryError("The approved Apple sign-in attempt was already used; no retry")
        with diagnostic_stage("anisette-catalog"):
            choices = servers()
        server = select_anisette_server(choices)
        progress("External attestation service")
        progress(server)
        progress("This service sees your IP and device attestation, not your password, token or verification code.")
        # Owner approved automatic continuation after this disclosure.
        # Account submission and the one-use attempt boundary stay unchanged.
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
            email, password = credential_form()
            email = email.strip()
            if "@" not in email or len(email) > 254:
                raise BoundaryError("Invalid Apple ID")
            if not password:
                raise BoundaryError("Empty password")
        private_write(marker, b"One approved local sign-in attempt consumed. Do not retry without new approval.\n")
        account = AppleAccount(email, provider, gs)
        try:
            progress('Signing in once...')
            with diagnostic_stage("apple-account-auth"):
                login_once(account, password)
            with diagnostic_stage("apple-account-token"):
                token = account.get_app_token()
            with diagnostic_stage("developer-provisioning"):
                with diagnostic_substage("developer-session"):
                    session = DeveloperSession(provider.get_anisette_data, token.token, account.spd["adsid"])
                    session.client_info = client_info.get("client_info", "")
                with diagnostic_substage("developer-list-teams"):
                    teams = p.list_teams(session)
                with diagnostic_substage("developer-select-team"):
                    if not teams or (not UPDATE_MODE and len(teams) != 1):
                        raise BoundaryError("Cannot safely choose one signing team")
                    team = teams[0]
                    if UPDATE_MODE:
                        update.selected_team(update_plan,team.team_id)
                        if update_plan.get('warnings'):
                            progress('Installed signing metadata differs or is incomplete. Continuing with the selected account team and coherent new profiles. iOS may reject the update; no uninstall or retry.')
                with diagnostic_substage("developer-bundle"):
                    bundle = update_plan['bundle'] if UPDATE_MODE else p.team_suffixed_bundle_id(BASE, team.team_id)
                    if not UPDATE_MODE and not allowed_bundle(bundle):
                        raise BoundaryError("Unexpected standalone bundle identity")
                with diagnostic_substage("developer-key"):
                    key_file = private / "signing-key.der"
                    if key_file.exists():
                        if key_file.is_symlink() or key_file.stat().st_mode & 0o077:
                            raise BoundaryError("Unsafe signing key storage")
                        key = p.load_private_key(key_file.read_bytes())
                    else:
                        # OpenSSL RSA-2048 via py3-cryptography (already the fast
                        # native path). Emulated i386 iSH can still take a while.
                        progress("Creating a new local signing key. This can take a few minutes in iSH.")
                        started = time.monotonic()
                        key = p.generate_private_key()
                        private_write(key_file, p.private_key_to_der(key))
                        progress("Local signing key created in %ds." % int(time.monotonic() - started))
                progress('Preparing exact Mirsa app and extension signing profiles. Revocation requires separate confirmation.' if UPDATE_MODE else 'Preparing the test app signing profile. Revocation requires your separate confirmation.')
                # Sub-step progress from the provisioning modules (fixed labels).
                p.progress_sink = progress
                p.role_label = lambda b: 'main app' if b == bundle else 'extension'
                progress("Checking reusable signing certificate.")
                with diagnostic_substage("developer-certificate"):
                    from mirsa_ashell.certificate_choice import retrieve
                    cert, key = retrieve(session, team, key, Path.home(), timed_choice_prompt)
                    # Recovery may select another existing local key. Preserve it
                    # under its public-key fingerprint before any profile request.
                    from mirsa_ashell.provision_resume import preserve_key
                    preserve_key(private, key)
                progress("Checking registered device.")
                with diagnostic_substage("developer-device"):
                    p.ensure_device_registered(session, team, "Mirsa Signcheck iPhone", udid)
                progress("Checking existing app identifiers.")
                with diagnostic_substage("developer-appids"):
                    identifiers={update.profile_bundle(update_plan,b):'Mirsa' for b in update_plan['components']} if UPDATE_MODE else {bundle:'Mirsa Signcheck Test'}
                    app_ids = p.register_app_ids(session, team, identifiers)
                progress("Validating cached profiles or downloading missing profiles.")
                with diagnostic_substage("developer-profile"):
                    if UPDATE_MODE:
                        if UPDATE_MODE:
                            group='group.'+bundle
                            progress('App group: checking existing group.')
                            group_obj=p.ensure_app_group(session,team,'Mirsa',group)
                            update.require(type(group_obj) is dict and group_obj.get('identifier')==group,'invalid-app-groups')
                            group_id=group_obj.get('applicationGroup')
                            update.require(type(group_id) is str and re.fullmatch(r'[A-Za-z0-9]{1,128}',group_id) is not None,'invalid-app-groups')
                            for b,app_id in app_ids.items():
                                role='main app' if b==bundle else 'extension'
                                if p.app_group_feature_enabled(app_id):
                                    progress('App group capability already enabled ('+role+').')
                                else:
                                    progress('App group capability: enabling ('+role+').')
                                    p.enable_app_group_feature(session,team,app_id)
                                progress('App group: assigning to App ID ('+role+').')
                                p.assign_app_group(session,team,app_id,group_id)
                        # Provision each distinct validated profile identity once. Setup
                        # ReuseMain shares the exact encoded main profile with its extension.
                        from mirsa_ashell.provision_resume import profile_for
                        selected_profiles={}
                        for b in identifiers:
                            role='main app' if b==bundle else 'extension'
                            progress('Profile ('+role+'): checking cached profile, else downloading.')
                            selected_profiles[b]=profile_for(private,session,team,app_ids[b],cert,udid,b)
                            progress('Profile ('+role+'): ready.')
                        profiles={b:selected_profiles[update.profile_bundle(update_plan,b)] for b in update_plan['components']}
                    else:
                        from mirsa_ashell.provision_resume import profile_for
                        profiles={bundle:profile_for(private,session,team,app_ids[bundle],cert,udid,bundle)}
            with diagnostic_stage("local-signing"):
                # Diagnostics only: fixed step labels, elapsed-second progress and
                # one preflight note. Signing and session refusal are unchanged.
                steps = sign.SigningProgress(progress)
                session_file = private / "session-for-mirsa.plist"
                session_handoff_preflight(session_file)
                steps.say("starting local signing (several minutes in iSH)")
                with diagnostic_substage("signing-identity"):
                    identity = sign.SigningIdentity(p.private_key_to_der(key), cert.cert_der)
                if UPDATE_MODE:
                    signed,report=sign.sign_ipa(selected_input(),identity,profiles,team.team_id,udid,tmp/'signed',update_plan=update_plan,progress=steps)
                else:
                    signed, report = sign.sign_ipa(ROOT / "testapp-unsigned.ipa", identity, profiles, team.team_id, udid, tmp / "signed", progress=steps)
                with diagnostic_substage("signing-bundle-check"):
                    if report.get("bundle_id") != bundle:
                        raise signing_refusal("Signed bundle mismatch", "bundle-mismatch")
                steps.say("verifying signed IPA again")
                with diagnostic_substage("signing-verify-outer"):
                    sign.verify_signed_ipa(signed, bundle, identity, profiles, update_plan=update_plan, progress=steps)
                if UPDATE_MODE:
                    # Bind native upload to the verified artifact and selected target; installed metadata is advisory.
                    device['selected_team']=team.team_id
                    device['target_bundle']=bundle
                    steps.say("hashing signed IPA")
                    with diagnostic_substage("signing-artifact-hash"):
                        device['artifact_sha256']=hashlib.sha256(Path(signed).read_bytes()).hexdigest()
                    with diagnostic_substage("signing-verified-write"):
                        device['certificate_der']=cert.cert_der
                        verified_update=tmp/"verified-update.plist"
                        private_write(verified_update,plistlib.dumps(device))
                # Setup receives only the bounded private session handoff after
                # confirmed installation. Full Mirsa mode retains local-only state.
                steps.say("saving private session handoff")
                write_session_handoff(session_file, lambda: plistlib.dumps(
                    setup_session_handoff(email,account.spd,token.token,team.team_id,bundle,cert.cert_der)
                    if SETUP_MODE else {"email":email,"spd":account.spd,
                        "certificate":cert.cert_der,"team":team.team_id,"bundle":bundle}))
                steps.say("local signing finished")
            progress('Signature consistency verified. Checking that Mirsa can still be selected before upload. iOS decides update compatibility.' if UPDATE_MODE else 'Signature verified. Installing the standalone test app...')
            with diagnostic_stage("device-install"):
                if UPDATE_MODE:
                    if SETUP_MODE:
                        device_command([str(binary),'--install-mirsa-setup',str(signed),str(verified_update),str(session_file)])
                    else:
                        device_command([str(binary),'--install-mirsa-update',str(signed),str(verified_update)])
                else:
                    device_command([str(binary), "--install-test", str(signed), bundle])
            progress('Mirsa Setup installation completed. Secure session handoff is unavailable in this branch; no session or pairing secrets were transferred.' if SETUP_MODE else 'Mirsa installation completed. Launch has not been tested.' if UPDATE_MODE else 'Installed. This signature test app closes when opened. It contains no account data.')
        finally:
            password = None
            account.drop()

if __name__ == "__main__":
    try:
        if sys.argv[1:] not in (['--mirsa-update'],['--mirsa-setup']):
            raise BoundaryError('Download only. A new approved attempt is required; no automatic sign-in or install.')
        UPDATE_MODE=True
        SETUP_MODE=sys.argv[1:] == ['--mirsa-setup']
        main()
    except (Exception, KeyboardInterrupt) as exc:
        # Never reflect upstream HTTP bodies, passwords, tokens, account or UDID.
        progress("Stopped without another sign-in. No apps deleted. Any confirmed revocation is not undone.", file=sys.stderr)
        progress("Error details", file=sys.stderr)
        safe_summary=error_summary(exc)
        progress(safe_summary, file=sys.stderr)
        try:
            from mirsa_ashell.installer_report import report_once
            report_once(safe_summary, emit=lambda text:progress(text,file=sys.stderr))
        except (Exception,KeyboardInterrupt):
            # Error reporting is best effort, never recursive and never a retry.
            pass
        sys.exit(1)
