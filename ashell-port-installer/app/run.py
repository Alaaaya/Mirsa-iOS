"""Local a-Shell guarded Mirsa update. Importing this module starts no actions."""
import contextlib
import sys
if sys.version_info < (3, 9):
    raise SystemExit("Python 3.9 or newer required. Stopped before any connection or sign-in.")

import datetime, getpass, hashlib, json, os, plistlib, re, ssl, tempfile, time
from urllib.error import HTTPError, URLError
from pathlib import Path
ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "vendor"))
from mirsa_ashell.errors import BoundaryError, AppleStatusError, signing_refusal
from mirsa_ashell.install_diagnostics import InstallError, from_stderr
from mirsa_ashell import install_diagnostics as native_diag
from mirsa_ashell import provisioning as p, sign
from mirsa_ashell.grandslam import AppleAccount, GrandSlam
from mirsa_ashell.anisette import RemoteV3AnisetteProvider, DirectoryKV, servers
from mirsa_ashell.devsession import DeveloperSession
from mirsa_ashell.security import StateStore
from mirsa_ashell.net import diagnostic_stage, diagnostic_substage, error_summary
UPDATE_MODE=True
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
import mirsa_progress as ui

# Certificate revocation screens cancel without revoking when unanswered.
CERT_PROMPT_TIMEOUT = 180

def timed_choice_prompt(prompt):
    from mirsa_tui import text_prompt as tui_prompt
    if choice_prompt is tui_prompt:
        return choice_prompt(prompt, timeout=CERT_PROMPT_TIMEOUT)
    return choice_prompt(prompt)  # offline test adapters

def password_prompt(label):
    if not sys.stdin.isatty():
        raise BoundaryError("A local interactive a-Shell terminal is required")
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
    progress("Stay in a-Shell with the screen awake. Delivery is not guaranteed.")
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

class _Live:
    """Typed progress rendered with the retained terminal board."""
    def __init__(self, mode):
        self.mode = mode
        self.last_plain = -1
        self.last_heartbeat = time.monotonic()
        self.started = time.monotonic()
    def progress_event(self, event):
        board = ui.active()
        if event[0] == 'upload':
            _, pct, chunk, chunks, done, total = event
            info = 'chunk %d/%d %s %.1f / %.1f MB' % (chunk, chunks, '·' if board and board.glyph['dot'] == '·' else '-', done / 1e6, total / 1e6)
            if board is not None:
                if board.current is None or board.current.key != 'upload':
                    ui.begin('upload')
                ui.step_progress(pct / 100.0, info)
            elif pct // 10 != self.last_plain // 10 or pct == 100 and self.last_plain != 100:
                self.last_plain = pct
                progress('Upload: %d%% (chunk %d/%d, %.1f of %.1f MB).' % (pct, chunk, chunks, done / 1e6, total / 1e6))
        else:
            _, pct, status = event
            words = re.sub(r'(?<!^)(?=[A-Z])', ' ', status).capitalize() if status != 'Other' else 'Working'
            if board is not None:
                if board.current is None or board.current.key != 'install':
                    ui.begin('install')
                ui.step_progress(None if pct is None else pct / 100.0, 'iOS: ' + words)
            elif pct is not None and pct // 10 != self.last_plain // 10:
                self.last_plain = pct
                progress('Installing: %d%% (%s).' % (pct, words))
    def tick(self):
        if ui.active():
            ui.tick()
        elif self.mode and time.monotonic() - self.last_heartbeat >= 30:
            self.last_heartbeat = time.monotonic()
            progress('Device step still running (%ds elapsed).' % int(time.monotonic() - self.started))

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

SIGN_IN_HINT = ['']

def report_identity(plan):
    """Plain, stop-free notes: signed identity entitlements vs the installed signature."""
    from mirsa_ashell import update
    rows = update.identity_report(plan)
    labels = {'application-identifier': 'application identifier', update.TEAM_KEY: 'team identifier',
              update.KEYCHAIN: 'keychain groups', update.GROUP: 'app groups'}
    main_rows = {key: state for role, key, state in rows if role == 'main'}
    if not main_rows or all(state == 'not-installed' for state in main_rows.values()):
        return
    if any(state == 'team-differs' for state in main_rows.values()):
        progress('Warning: the selected Apple account team differs from the team of the installed Mirsa. '
                 'Keychain items are team-prefixed, so the updated Mirsa can never read the old saved sign-in. '
                 'Sign in once in Mirsa after the update. Continuing; no uninstall.', keep=True)
        SIGN_IN_HINT[0] = 'Mirsa will ask for your Apple ID once: the signing team changed.'
        return
    same = [labels[k] for k, v in main_rows.items() if v == 'same']
    differs = [labels[k] for k, v in main_rows.items() if v == 'differs']
    unknown = [labels[k] for k, v in main_rows.items() if v == 'not-reported']
    if same:
        progress('Same as the installed Mirsa: ' + ', '.join(same) + '.')
    if differs:
        progress('Differs from the installed Mirsa: ' + ', '.join(differs) +
                 '. Mirsa may not see its saved sign-in. Continuing; no uninstall.', keep=True)
        SIGN_IN_HINT[0] = 'If Mirsa asks for your Apple ID, sign in once in Mirsa.'
    if unknown:
        progress('The device did not report the installed ' + ' or '.join(unknown) +
                 '; using the selected profile values. Mirsa may ask for sign-in once.', keep=True)
        SIGN_IN_HINT[0] = 'If Mirsa asks for your Apple ID, sign in once in Mirsa.'
    notes = [k for c in plan.get('components', {}).values() for k in c.get('identity_notes', [])]
    if notes:
        progress('The new profile does not allow the installed ' + ', '.join(sorted(set(labels.get(n, n) for n in notes))) +
                 '; the profile values were used instead.', keep=True)

def _report_text(text):
    from mirsa_ashell import installer_report
    if not ui.started():
        return text
    return {installer_report.SUCCESS_MESSAGE: 'Report sent to Kat.',
            installer_report.UNAVAILABLE_MESSAGE: 'Could not send the report to Kat automatically; send the details shown here.'}.get(text, text)

def _run_pipeline(ipa_path, state_dir, attempt_id, background_check=None):
    background_check = background_check or (lambda: None)
    background_check()
    os.umask(0o077)
    with diagnostic_stage("startup"):
        from mirsa_ashell.net import diagnostic_substage
        with diagnostic_substage("dependency-preflight"):
            from mirsa_ashell.auth import _srp
            _srp()
    if not sys.stdin.isatty():
        raise BoundaryError("Run inside your local interactive a-Shell terminal")
    SIGN_IN_HINT[0] = ''
    if UPDATE_MODE and not ui.started():
        ui.start()
    private = Path(state_dir) / "signing"
    store = StateStore(private)
    import device_transport
    ui.begin('device')
    progress("Connect Wi-Fi and enable LocalDevVPN. Keep a-Shell open.\nChecking secure pairing before sign-in.")
    with store.locked(), _open_transport(state_dir, background_check=background_check) as transport, tempfile.TemporaryDirectory(prefix="run-", dir=private) as tmp:
        tmp = Path(tmp)
        update_plan=None
        if UPDATE_MODE:
            from mirsa_ashell import update
            with diagnostic_stage('startup'), diagnostic_substage('update-input'):
                update.verify_input(Path(ipa_path))
        with diagnostic_stage("device-connection"):
            device = transport.snapshot()
        with diagnostic_stage('device-metadata'):
            if type(device) is not dict or len(plistlib.dumps(device)) > 1024*1024:
                raise BoundaryError('Invalid private device metadata')
            if UPDATE_MODE:
                update_plan=update_snapshot_plan(device)  # Select one usable target before any account submission; installed identity hints do not gate signing.
                progress('One installed Mirsa selected. Installed identity differences are warnings only. iOS decides whether the update is allowed. No uninstall.' if update_plan['mode']=='update' else 'No installed Mirsa found in the complete catalog. Fresh identity will use the selected account team.')
            with diagnostic_substage('device-identifier'):
                udid = device['udid']
                if not isinstance(udid, str) or not re.fullmatch(r"[A-Fa-f0-9-]{20,64}", udid):
                    raise BoundaryError("Invalid device identifier")
        marker = private / ("apple-login-" + attempt_id)
        if marker.exists():
            raise BoundaryError("The approved Apple sign-in attempt was already used; no retry")
        ui.begin('signin')
        with diagnostic_stage("anisette-catalog"):
            choices = servers()
        server = select_anisette_server(choices)
        # Disclosure stays visible above the live step box.
        progress("External attestation service", keep=True)
        progress(server, keep=True)
        progress("This service sees your IP and device attestation, not your password, token or verification code.", keep=True)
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
            background_check()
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
                background_check()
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
                        # RSA-2048 uses the installed cryptography backend.
                        progress("Creating a new local signing key.")
                        started = time.monotonic()
                        key = p.generate_private_key()
                        private_write(key_file, p.private_key_to_der(key))
                        progress("Local signing key created in %ds." % int(time.monotonic() - started))
                progress('Preparing exact Mirsa app and extension signing profiles. No automatic revocation.' if UPDATE_MODE else 'Preparing the test app signing profile. Revocation requires your separate confirmation.')
                # Sub-step progress from the provisioning modules (fixed labels).
                p.progress_sink = progress
                p.role_label = lambda b: 'main app' if b == bundle else 'extension'
                ui.begin('certificate')
                progress("Checking reusable signing certificate.")
                with diagnostic_substage("developer-certificate"):
                    from mirsa_ashell.certificate_choice import retrieve
                    background_check()
                    cert, key = retrieve(session, team, key, Path(state_dir), timed_choice_prompt)
                    # Recovery may select another existing local key. Preserve it
                    # under its public-key fingerprint before any profile request.
                    from mirsa_ashell.provision_resume import preserve_key
                    preserve_key(private, key)
                ui.begin('appid')
                progress("Checking registered device.")
                with diagnostic_substage("developer-device"):
                    p.ensure_device_registered(session, team, "Mirsa iPhone", udid)
                progress("Checking existing app identifiers.")
                with diagnostic_substage("developer-appids"):
                    identifiers={update.profile_bundle(update_plan,b):'Mirsa' for b in update_plan['components']} if UPDATE_MODE else {bundle:'Mirsa Signcheck Test'}
                    app_ids = p.register_app_ids(session, team, identifiers)
                ui.begin('profiles')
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
            ui.begin('signing')
            with diagnostic_stage("local-signing"):
                # Diagnostics only: fixed step labels, elapsed-second progress and
                # one preflight note. Signing and session refusal are unchanged.
                steps = sign.SigningProgress(progress)
                steps.say("starting local signing")
                with diagnostic_substage("signing-identity"):
                    identity = sign.SigningIdentity(p.private_key_to_der(key), cert.cert_der)
                if UPDATE_MODE:
                    signed,report=sign.sign_ipa(Path(ipa_path),identity,profiles,team.team_id,udid,tmp/'signed',update_plan=update_plan,progress=steps)
                else:
                    signed, report = sign.sign_ipa(Path(ipa_path), identity, profiles, team.team_id, udid, tmp / "signed", progress=steps)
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
                steps.say("local signing finished")
            if UPDATE_MODE:
                report_identity(update_plan)
            progress('Signature consistency verified. Checking that Mirsa can still be selected before upload. iOS decides update compatibility.' if UPDATE_MODE else 'Signature verified. Installing the standalone test app...')
            ui.begin('upload')
            with diagnostic_stage("device-install"):
                # Repeat the full signed-artifact boundary in process before transport upload.
                from verify_update_artifact import verify
                verify(signed, verified_update)
                background_check()
                transport.bind_artifact(signed, device)
                result = transport.install(signed, device, on_progress=transport_progress)
                if not result.confirmed:
                    raise InstallError('install-status', 'ConnectionError')
            ui.end('install')
            if result.cleanup_warning:
                ui.end('cleanup', 'warn', status_text='warn')
                progress('Warning only: staging cleanup failed after confirmed installation. The update is installed.')
            ui.end('handoff', 'skipped', status_text='skipped')
            progress('Session handoff skipped: Mirsa has no compatible consumer. No session handoff file was created.')
            ui.styled('Mirsa installation completed. Launch has not been tested.' if UPDATE_MODE else 'Installed. This signature test app closes when opened. It contains no account data.', 'green', bold=True, mark='done')
            if UPDATE_MODE and SIGN_IN_HINT[0]:
                ui.styled(SIGN_IN_HINT[0], 'dim')
        finally:
            password = None
            account.drop()



def transport_progress(event):
    """Consume frozen adapter events; no arbitrary device text reaches the UI."""
    from device_transport.adapter import ProgressEvent
    from mirsa_ashell.install_diagnostics import INSTALL_STATUSES
    if type(event) is not ProgressEvent:
        return
    if event.phase == 'upload':
        done, total, chunk, chunks = event.done, event.total, event.chunk, event.chunks
        if (all(type(n) is int for n in (done, total, chunk, chunks))
                and 0 <= done <= total <= 64*1024*1024 and total > 0
                and 0 <= chunk <= chunks <= 1000000):
            _Live(True).progress_event(('upload', done * 100 // total, chunk, chunks, done, total))
    elif event.phase == 'install':
        pct = event.percent
        if pct is not None and (type(pct) is not int or not 0 <= pct <= 100):
            return
        status = event.status if type(event.status) is str and event.status in INSTALL_STATUSES else 'Other'
        _Live(True).progress_event(('install', pct, status))
    elif event.phase == 'warning' and event.status == 'cleanup-failed':
        progress('Warning only: staging cleanup failed after confirmed installation.')


class PairingRequired(InstallError):
    def __init__(self, missing=False):
        super().__init__('install-connection', 'LocalValidationError')
        self.missing = missing


def _check_pairing(state_dir):
    # Only ENOENT from lstat is a first run. A dangling symlink, malformed
    # record, unreadable path or missing peer pin is never treated as new.
    from device_transport.pairing.identity import PairingRecord
    path = Path(state_dir) / 'pairing.plist'
    try:
        path.lstat()
    except FileNotFoundError:
        raise PairingRequired(missing=True) from None
    except OSError:
        raise PairingRequired() from None
    try:
        PairingRecord.load(path)
    except (ValueError, TypeError, KeyError, OSError):
        raise PairingRequired() from None


def _pair_inline(state_dir, *, repair=False, background_check=None, net_info=None):
    import device_transport
    check = background_check or (lambda: None)
    check()
    if repair:
        answer = timed_choice_prompt(Prompt(
            'Saved pairing is invalid or no longer trusted. Explicitly re-pair this device now? [y/N]',
            kind='choice', options=(('No, stop', ''), ('Yes, re-pair', 'y'))))
        if answer != 'y':
            raise PairingRequired()
    progress('Connect to Wi-Fi and enable LocalDevVPN. Keep a-Shell running while opening Settings.', keep=True)
    progress('Open Settings, Privacy & Security, Developer Mode, then Pair with Mirsa. Accept Trust if iOS asks. '
             'If Pair with Mirsa is missing, turn Wi-Fi off and on, reconnect, and check LocalDevVPN.', keep=True)
    progress('After tapping Pair with Mirsa, return to a-Shell to read the code, then enter it in Settings. '
             'Return here after pairing. Installation continues in this same command.', keep=True)
    board = ui.active()

    def emit_code(pin):
        if type(pin) is not str or not re.fullmatch(r'[0-9]{6}', pin):
            raise BoundaryError('Invalid local pairing code')
        check()
        # Only the local retained renderer receives the code, never diagnostics.
        if board is not None:
            board.pairing_code(pin)
        else:
            ui.show_pairing_code(pin)
    try:
        device_transport.pair(state_dir, emit_code=emit_code, net_info=net_info, check_active=check)
        _check_pairing(state_dir)
        check()
    finally:
        if board is not None:
            board.pairing_code(None)
    progress('Secure pairing saved. Continuing with Mirsa installation.', keep=True)


def prepare_device_pairing(state_dir, *, background_check=None, net_info=None):
    """Same-command first stage, before IPA download or Apple account actions."""
    if UPDATE_MODE and not ui.started():
        ui.start()
    ui.begin('device')
    with diagnostic_stage('device-connection'):
        try:
            _check_pairing(state_dir)
        except PairingRequired as exc:
            _pair_inline(state_dir, repair=not exc.missing,
                         background_check=background_check, net_info=net_info)


@contextlib.contextmanager
def _open_transport(state_dir, background_check=None):
    import device_transport
    prepare_device_pairing(state_dir, background_check=background_check)
    with contextlib.ExitStack() as stack:
        try:
            transport = stack.enter_context(device_transport.open_transport(state_dir, on_progress=transport_progress))
        except Exception as exc:
            if not isinstance(_transport_failure(exc), PairingRequired):
                raise
            # Only an authenticated-connection trust failure permits an explicit
            # repair here. Never catch/retry the installer's yielded body.
            _pair_inline(state_dir, repair=True, background_check=background_check)
            transport = stack.enter_context(device_transport.open_transport(state_dir, on_progress=transport_progress))
        yield transport


def _transport_failure(exc):
    from device_transport.adapter import TransportError
    from device_transport.snapshot import SnapshotError
    from device_transport.device.session import NotPaired as SessionNotPaired
    from device_transport.device.rppairing import NotPaired
    from mirsa_ashell.net import exception_chain
    for item in reversed(exception_chain(exc)):
        if isinstance(item, (NotPaired, SessionNotPaired)):
            return PairingRequired()
        if isinstance(item, (TransportError, SnapshotError)):
            return InstallError(item.substage, item.local_class, item.protocol_error)
    return exc


def validate_manifest(package_root=None):
    """Validate the full unpacked package against its outer-pinned manifest.

    Parent emits manifest.json with files mapping relative paths to SHA256.
    The immutable downloader's package hash authenticates this manifest.
    """
    from mirsa_ashell.security import no_symlink_path
    root = no_symlink_path(package_root or ROOT.parent)
    manifest = root / 'manifest.json'
    if manifest.is_symlink() or not manifest.is_file() or manifest.stat().st_size > 4*1024*1024:
        raise BoundaryError('Missing package integrity manifest')
    value = json.loads(manifest.read_text())
    entries = value.get('files') if type(value) is dict else None
    if type(entries) is not dict or not entries:
        raise BoundaryError('Invalid package integrity manifest')
    actual = set()
    for candidate in root.rglob('*'):
        relative = candidate.relative_to(root)
        if '__pycache__' in relative.parts:
            continue
        if candidate.is_symlink():
            raise BoundaryError('Symlink in package')
        if candidate.is_file() and str(relative) != 'manifest.json':
            actual.add(relative.as_posix())
    if actual != set(entries):
        raise BoundaryError('Package integrity inventory mismatch')
    for name, expected in entries.items():
        path = Path(name)
        if (path.is_absolute() or '..' in path.parts or path.as_posix() != name
                or type(expected) is not str or re.fullmatch(r'[0-9a-f]{64}', expected) is None):
            raise BoundaryError('Invalid package integrity path')
        digest = hashlib.sha256()
        with (root / path).open('rb') as source:
            for block in iter(lambda: source.read(65536), b''):
                digest.update(block)
        if digest.hexdigest() != expected:
            raise BoundaryError('Package source integrity mismatch')


def _safe_failure(exc):
    exc = _transport_failure(exc)
    summary = error_summary(InstallError(exc.substage, exc.local_class, exc.protocol) if type(exc) is PairingRequired else exc)
    board = ui.active()
    if board is not None:
        current = board.current
        if current is not None:
            ui.end(current.key, 'failed', status_text='failed')
        board.close()
    progress('Stopped. No automatic retry. No apps deleted.', file=sys.stderr)
    progress(ui.diagnostic_text(summary), file=sys.stderr)
    if isinstance(exc, PairingRequired):
        progress('Pairing was not completed. Run the same installer command to pair this device and install Mirsa. Existing pairing is replaced only after explicit confirmation.', file=sys.stderr)
    try:
        from mirsa_ashell.installer_report import report_once
        report_once(summary, emit=lambda text: progress(_report_text(text), file=sys.stderr))
    except (Exception, KeyboardInterrupt):
        pass
    return summary


class InstallerStopped(BoundaryError):
    """Only a fixed-vocabulary safe summary escapes the application."""
    def __init__(self, summary):
        super().__init__('Installer stopped without retry')
        self.safe_summary = summary


def run_installer(ipa_path, state_dir, attempt_id, background_check=None):
    """One authorized attempt. Pairing runs first, inline, before Apple sign-in.

    state_dir is an injected private Documents directory, never HOME.
    Caller must authenticate its chosen attempt_id and immutable IPA download.
    A killed or failed attempt marker is retained and never resumed here.
    """
    try:
        if type(attempt_id) is not str or re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_-]{0,95}', attempt_id) is None:
            raise BoundaryError('Invalid approved attempt identifier')
        validate_manifest()
        state = StateStore(state_dir)
        ipa = Path(ipa_path)
        from mirsa_ashell.security import no_symlink_path
        no_symlink_path(ipa)
        if not ipa.is_file():
            raise BoundaryError('Missing verified runtime IPA')
        with state.locked():
            marker = state.path / ('attempt-' + attempt_id)
            private_write(marker, b'Attempt consumed. Outcome may be unknown; no automatic retry.\n')
            _run_pipeline(ipa, state.path, attempt_id, background_check=background_check)
        return {'confirmed': True, 'handoff': 'skipped'}
    except (Exception, KeyboardInterrupt) as exc:
        summary = _safe_failure(exc)
        raise InstallerStopped(summary) from None
