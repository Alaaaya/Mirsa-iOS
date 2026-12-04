"""Local iSH guarded Mirsa update (legacy standalone path is test-only). Never runs Apple authentication in CI."""
import sys
if sys.version_info < (3, 9):
    raise SystemExit("Python 3.9 or newer required. Stopped before any connection or sign-in.")

import datetime, getpass, hashlib, json, os, plistlib, re, selectors, ssl, subprocess, tempfile, time
from urllib.error import HTTPError, URLError
from pathlib import Path
ROOT = Path(__file__).resolve().parent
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
UPDATE_MODE=False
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

SESSION_PREFLIGHT_NOTE = "Note: an earlier session handoff file exists; it will be replaced (0600) at the end of signing."

def session_handoff_preflight(session_file):
    # Diagnostic only: report, never remove or fail. The refusal stays at the end.
    with diagnostic_substage("signing-preflight"):
        if os.path.lexists(str(session_file)):
            progress(SESSION_PREFLIGHT_NOTE)
            return True
    return False

def replace_private(path, data):
    """Atomic 0600 replace: new file (O_EXCL|O_NOFOLLOW), fsync, rename over the
    old name, fsync the directory. A symlink at the name is replaced, never followed."""
    path = Path(path)
    if path.is_dir() and not path.is_symlink():
        raise signing_refusal("Session handoff path is a directory", "session-exists")
    tmp = path.with_name(".%s.%d.tmp" % (path.name, os.getpid()))
    if os.path.lexists(str(tmp)):
        os.unlink(str(tmp))
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(str(tmp), 0o600)
        os.replace(str(tmp), str(path))
    except BaseException:
        if os.path.lexists(str(tmp)):
            os.unlink(str(tmp))
        raise
    try:
        dfd = os.open(str(path.parent), os.O_RDONLY)
        try:
            os.fsync(dfd)
        finally:
            os.close(dfd)
    except OSError:
        pass

def session_payload(email, spd, certificate, team, bundle, now=None):
    """Private handoff for Mirsa: account email and session (spd) only, never the password."""
    now = datetime.datetime.now(datetime.timezone.utc) if now is None else now
    return plistlib.dumps({"schema": 1, "email": email, "spd": spd, "certificate": certificate,
                           "team": team, "bundle": bundle,
                           "created_at": now.replace(tzinfo=None, microsecond=0)})

def write_session_handoff(session_file, encode):
    with diagnostic_substage("signing-session-write"):
        # wifi-24 stopped here on a stale file; replace it atomically instead.
        replace_private(session_file, encode())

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

HELPER_TIMEOUT = 510
_NATIVE_MODES = ('--install-test', '--install-mirsa-update', '--mirsa-update-info')
_CONFIRM_MODE = {'--install-mirsa-update': 'update', '--install-test': 'standalone'}
_OUTPUT_LIMIT = 1024 * 1024

def _real_subprocess_run():
    # Offline tests replace subprocess.run with adapters; production streams.
    run = subprocess.run
    return getattr(run, '__module__', None) == 'subprocess' and getattr(run, '__name__', '') == 'run'

def stream_helper(args, on_line, timeout=HELPER_TIMEOUT, clock=time.monotonic, on_tick=None):
    """Run the fixed local helper and hand each complete output line to on_line as it
    arrives. Unbuffered pipe reads with poll() (1 s timeout) and time.monotonic() only:
    no signals, timers or threads. Returns a CompletedProcess like subprocess.run."""
    proc = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
    deadline = clock() + timeout
    names = {proc.stdout.fileno(): 'stdout', proc.stderr.fileno(): 'stderr'}
    pending = {'stdout': b'', 'stderr': b''}
    collected = {'stdout': [], 'stderr': []}
    size = 0
    def emit(name, raw):
        text = raw.decode('utf-8', 'replace').rstrip('\r')
        collected[name].append(text)
        on_line(name, text)
    selector = getattr(selectors, 'PollSelector', selectors.SelectSelector)()
    try:
        for fileobj in (proc.stdout, proc.stderr):
            selector.register(fileobj, selectors.EVENT_READ)
        while selector.get_map():
            remaining = deadline - clock()
            if remaining <= 0:
                raise subprocess.TimeoutExpired(args, timeout)
            for key, _ in selector.select(min(1.0, remaining)):
                name = names[key.fd]
                chunk = os.read(key.fd, 65536)
                if not chunk:
                    selector.unregister(key.fileobj)
                    if pending[name]:
                        emit(name, pending[name])
                        pending[name] = b''
                    continue
                size += len(chunk)
                if size > _OUTPUT_LIMIT:
                    raise InstallError('install-helper', 'ResponseLimit')
                data = pending[name] + chunk
                *complete, pending[name] = data.split(b'\n')
                for raw in complete:
                    emit(name, raw)
            if on_tick is not None:
                on_tick()
        while proc.poll() is None:
            if clock() >= deadline:
                raise subprocess.TimeoutExpired(args, timeout)
            time.sleep(0.05)
    finally:
        selector.close()
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        for pipe in (proc.stdout, proc.stderr):
            pipe.close()
    return subprocess.CompletedProcess(args, proc.returncode, '\n'.join(collected['stdout']) + '\n',
                                       '\n'.join(collected['stderr']) + '\n')

def helper_capabilities(binary):
    """Fixed capability words a helper declares in its own binary (read, never run)."""
    try:
        data = Path(binary).read_bytes()
    except OSError:
        return frozenset()
    match = re.search(rb'MIRSA_HELPER_CAPS_V1((?: [a-z][a-z-]{1,24}){1,16});', data)
    return frozenset(match.group(1).decode('ascii').split()) if match else frozenset()

HANDOFF_CONSUMER_MARKER = b'MIRSA_ISH_HANDOFF_CONSUMER_V1'

def mirsa_consumes_handoff(ipa):
    """True only when the Mirsa build being installed contains the Swift handoff reader."""
    import zipfile
    try:
        with zipfile.ZipFile(ipa) as z:
            info = z.getinfo('Payload/Mirsa.app/Mirsa')
            if info.file_size > 256 * 1024 * 1024:
                return False
            tail = b''
            with z.open(info) as f:
                for block in iter(lambda: f.read(1024 * 1024), b''):
                    if HANDOFF_CONSUMER_MARKER in tail + block:
                        return True
                    tail = block[-len(HANDOFF_CONSUMER_MARKER):]
    except (OSError, KeyError, ValueError, RuntimeError):
        return False
    except Exception:
        return False
    return False

class NativeResult:
    __slots__ = ('cleanup_warning', 'handoff', 'afc')
    def __init__(self, cleanup_warning=None, handoff=None, afc=()):
        self.cleanup_warning, self.handoff, self.afc = cleanup_warning, handoff, tuple(afc)

class _Live:
    """Live translation of fixed native lines into progress, step marks and bars."""
    def __init__(self, mode):
        self.mode = mode
        self.last_plain = -1
        self.last_heartbeat = time.monotonic()
        self.started = time.monotonic()
    def line(self, _name, line):
        event = native_diag.progress_event(line)
        if event is not None:
            self.progress_event(event)
            return
        if line.startswith(('MIRSA_INSTALL_', 'MIRSA_AFC_V1', 'MIRSA_HANDOFF_V1', 'MIRSA_PREFLIGHT_V1')):
            return
        _translate_native_line(line)
        if line == 'Installing verified Mirsa update. No uninstall; iOS decides compatibility.':
            ui.begin('install', 'Upload finished. iOS is installing the update.')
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

def _translate_native_line(line):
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

def device_command(args):
    # Native helper output is translated to fixed English. Never relay arbitrary
    # native errors or raw server responses. Install output streams live.
    mode = args[1] if len(args) > 1 else None
    live = _Live(mode in _CONFIRM_MODE)
    streamed = _real_subprocess_run() and mode in _CONFIRM_MODE
    try:
        if streamed:
            result = stream_helper(args, live.line, on_tick=live.tick)
            if result.returncode != 0:
                raise subprocess.CalledProcessError(result.returncode, args, output=result.stdout, stderr=result.stderr)
        else:
            result = subprocess.run(args, check=True, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, text=True, encoding="utf-8", errors="replace", timeout=HELPER_TIMEOUT)
    except subprocess.CalledProcessError as exc:
        if mode in _NATIVE_MODES:
            stdout = exc.stdout if isinstance(exc.stdout, str) else ''
            stderr = exc.stderr if isinstance(exc.stderr, str) else ''
            warning = native_diag.cleanup_warning(exc.returncode, stdout, stderr, _CONFIRM_MODE.get(mode))
            if warning is not None:
                # installd already consumed the package: the update is installed.
                if not streamed:
                    for line in stdout.splitlines():
                        live.line('stdout', line)
                return NativeResult(warning, native_diag.handoff_result(stdout),
                                    [d for d in native_diag.afc_details(stderr) if d[0] == 'afc-cleanup'])
            error=from_stderr(stderr)
            if mode=='--mirsa-update-info':error._mirsa_stage='device-connection'
            raise error from None
        raise
    except subprocess.TimeoutExpired:
        if mode in _NATIVE_MODES:
            error=InstallError('install-total','TimeoutError')
            if mode=='--mirsa-update-info':error._mirsa_stage='device-connection'
            raise error from None
        raise
    stdout = getattr(result, "stdout", "")
    stderr = getattr(result, "stderr", "")
    stdout = stdout if isinstance(stdout, str) else ''
    stderr = stderr if isinstance(stderr, str) else ''
    if not streamed:
        # Native success text has a fixed grammar. Drop unknown output rather than
        # accidentally displaying a future upstream payload/traceback/credential.
        native = "\n".join(value for value in (stdout, stderr) if value)
        for line in native.splitlines():
            live.line('stdout', line)
    if mode not in _CONFIRM_MODE:
        return None
    warning = native_diag.cleanup_warning(0, stdout, stderr, _CONFIRM_MODE.get(mode))
    return NativeResult(warning, native_diag.handoff_result(stdout),
                        [d for d in native_diag.afc_details(stderr) if d[0] == 'afc-cleanup'])

# Exact native phrases are input matching only, never displayed as labels.
_DEVICE_PROGRESS = {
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
        progress('The device helper did not report the installed ' + ' or '.join(unknown) +
                 '; using the selected profile values. Mirsa may ask for sign-in once.', keep=True)
        SIGN_IN_HINT[0] = 'If Mirsa asks for your Apple ID, sign in once in Mirsa.'
    notes = [k for c in plan.get('components', {}).values() for k in c.get('identity_notes', [])]
    if notes:
        progress('The new profile does not allow the installed ' + ', '.join(sorted(set(labels.get(n, n) for n in notes))) +
                 '; the profile values were used instead.', keep=True)

def report_cleanup_warning(native):
    detail = native.afc[0] if native.afc else None
    details = ['afc_code=%d %s' % (detail[1], detail[2]), 'path=' + detail[3]] if detail else ['afc_code=unreported']
    reason = {'already-removed': 'iOS had already removed the uploaded package.',
              'after-confirm': 'Removing the uploaded package failed after iOS confirmed the install (iOS usually removes it itself).',
              'cleanup-failed': 'Removing the uploaded package failed after iOS confirmed the install.'}.get(native.cleanup_warning, '')
    if ui.active():
        ui.end('cleanup', 'warn', note='', details=details, status_text='warn')
        board = ui.active()
        if board is not None:
            board.find('cleanup').label = 'Staging cleanup (iOS did it)' if native.cleanup_warning != 'cleanup-failed' else 'Staging cleanup'
            board.draw(force=True)
    progress('Warning only: staging cleanup. ' + reason + ' The update is installed; nothing else was changed.')

def handoff_supported(binary, ipa):
    if 'handoff' not in helper_capabilities(binary):
        return False
    return mirsa_consumes_handoff(ipa)

HANDOFF_SKIPPED = ('Session handoff skipped: this device helper or Mirsa build cannot take it yet. '
                   'The private session file stays in ~/.mirsa (0600) and is replaced on the next run.')

def finish_handoff(native, attempted, session_file):
    result = native.handoff if native is not None else None
    if not attempted:
        ui.end('handoff', 'skipped', status_text='skipped')
        progress(HANDOFF_SKIPPED)
        return
    if result == ('ok',):
        try:
            os.unlink(str(session_file))  # Mirsa now holds the only copy; it deletes it on read.
        except FileNotFoundError:
            pass
        ui.end('handoff', 'done')
        progress('Session handed to Mirsa. Local copy deleted.')
        return
    substage, cls = (result[1], result[2]) if result and result[0] == 'failed' else ('handoff-write', 'HelperExit')
    summary = 'stage=session-handoff substage=%s local_class=%s' % (substage, cls)
    ui.end('handoff', 'failed', details=[summary.split(' ', 1)[1]], status_text='failed')
    progress('Session handoff failed; the update itself is installed. The private session file stays in ~/.mirsa (0600).', file=sys.stderr)
    progress(summary, file=sys.stderr)
    SIGN_IN_HINT[0] = 'Sign in once in Mirsa.'
    try:
        from mirsa_ashell.installer_report import report_once
        report_once(summary, emit=lambda text: progress(_report_text(text), file=sys.stderr))
    except (Exception, KeyboardInterrupt):
        pass

def _report_text(text):
    from mirsa_ashell import installer_report
    if not ui.started():
        return text
    return {installer_report.SUCCESS_MESSAGE: 'Report sent to Kat.',
            installer_report.UNAVAILABLE_MESSAGE: 'Could not send the report to Kat automatically; send the details shown here.'}.get(text, text)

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
    verify_payload()
    if not sys.stdin.isatty():
        raise BoundaryError("Run inside your local interactive iSH terminal")
    SIGN_IN_HINT[0] = ''
    if UPDATE_MODE:
        ui.start()
    private = Path.home() / ".mirsa" / "signcheck"
    store = StateStore(private)
    binary = ROOT / "mirsa-test-install-i386"
    with store.locked(), tempfile.TemporaryDirectory(prefix="run-", dir=private) as tmp:
        tmp = Path(tmp)
        device_info = tmp / "device.plist"
        ui.begin('device')
        progress("Connect Wi-Fi and enable LocalDevVPN. Keep iSH open.\nChecking secure pairing before sign-in.")
        update_plan=None
        if UPDATE_MODE:
            from mirsa_ashell import update
            with diagnostic_stage('startup'), diagnostic_substage('update-input'):
                update.verify_input(ROOT/'mirsa-update-unsigned.ipa')
        with diagnostic_stage("device-connection"):
            device_command([str(binary), "--mirsa-update-info" if UPDATE_MODE else "--test-info", str(device_info)])
        with diagnostic_stage('device-metadata'):
            with diagnostic_substage('device-snapshot-read'):
                # Bound the local helper output before parsing. Never print it.
                if device_info.is_symlink() or device_info.stat().st_size>1024*1024:
                    raise BoundaryError('Invalid private device metadata file')
                device = plistlib.loads(device_info.read_bytes())
            if UPDATE_MODE:
                update_plan=update_snapshot_plan(device)  # Select one usable target before any account submission; installed identity hints do not gate signing.
                progress('One installed Mirsa selected. Installed identity differences are warnings only. iOS decides whether the update is allowed. No uninstall.' if update_plan['mode']=='update' else 'No installed Mirsa found in the complete catalog. Fresh identity will use the selected account team.')
            with diagnostic_substage('device-identifier'):
                udid = device['udid']
                if not isinstance(udid, str) or not re.fullmatch(r"[A-Fa-f0-9-]{20,64}", udid):
                    raise BoundaryError("Invalid device identifier")
        marker = private / "apple-login-attempted"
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
                ui.begin('certificate')
                progress("Checking reusable signing certificate.")
                with diagnostic_substage("developer-certificate"):
                    from mirsa_ashell.certificate_choice import retrieve
                    cert, key = retrieve(session, team, key, Path.home(), timed_choice_prompt)
                    # Recovery may select another existing local key. Preserve it
                    # under its public-key fingerprint before any profile request.
                    from mirsa_ashell.provision_resume import preserve_key
                    preserve_key(private, key)
                ui.begin('appid')
                progress("Checking registered device.")
                with diagnostic_substage("developer-device"):
                    p.ensure_device_registered(session, team, "Mirsa Signcheck iPhone", udid)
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
                session_file = private / "session-for-mirsa.plist"
                session_handoff_preflight(session_file)
                steps.say("starting local signing (several minutes in iSH)")
                with diagnostic_substage("signing-identity"):
                    identity = sign.SigningIdentity(p.private_key_to_der(key), cert.cert_der)
                if UPDATE_MODE:
                    signed,report=sign.sign_ipa(ROOT/'mirsa-update-unsigned.ipa',identity,profiles,team.team_id,udid,tmp/'signed',update_plan=update_plan,progress=steps)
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
                # Private local session and key, never in the test app or uploaded.
                # Future real Mirsa handoff uses the approved Setup schema.
                steps.say("saving private session handoff")
                write_session_handoff(session_file, lambda: session_payload(email, account.spd,
                    cert.cert_der, team.team_id, bundle))
                steps.say("local signing finished")
            if UPDATE_MODE:
                report_identity(update_plan)
            progress('Signature consistency verified. Checking that Mirsa can still be selected before upload. iOS decides update compatibility.' if UPDATE_MODE else 'Signature verified. Installing the standalone test app...')
            handoff = UPDATE_MODE and handoff_supported(binary, ROOT / 'mirsa-update-unsigned.ipa')
            ui.begin('upload')
            with diagnostic_stage("device-install"):
                if UPDATE_MODE:
                    native = device_command([str(binary),'--install-mirsa-update',str(signed),str(verified_update)]
                                            + (['--handoff', str(session_file)] if handoff else []))
                else:
                    native = device_command([str(binary), "--install-test", str(signed), bundle])
            ui.end('install')
            if isinstance(native, NativeResult) and native.cleanup_warning:
                report_cleanup_warning(native)
            if UPDATE_MODE:
                finish_handoff(native if isinstance(native, NativeResult) else None, handoff, session_file)
            ui.styled('Mirsa installation completed. Launch has not been tested.' if UPDATE_MODE else 'Installed. This signature test app closes when opened. It contains no account data.', 'green', bold=True, mark='done')
            if UPDATE_MODE and SIGN_IN_HINT[0]:
                ui.styled(SIGN_IN_HINT[0], 'dim')
        finally:
            password = None
            account.drop()

if __name__ == "__main__":
    try:
        if sys.argv[1:] != ['--mirsa-update']:
            raise BoundaryError('Download only. A new approved attempt is required; no automatic sign-in or install.')
        UPDATE_MODE=True
        main()
    except (Exception, KeyboardInterrupt) as exc:
        # Never reflect upstream HTTP bodies, passwords, tokens, account or UDID.
        safe_summary=error_summary(exc)
        board=ui.active()
        if board is not None:
            failed=board.current.key if board.current is not None else None
            if failed:
                fields=dict(t.partition('=')[::2] for t in safe_summary.split() if '=' in t)
                details=[' '.join(x for x in (fields.get('substage',''),fields.get('local_class','')) if x)]
                if 'afc_code' in fields:
                    details.append(('afc_code='+fields['afc_code']+' '+fields.get('afc_name','')).strip())
                if 'afc_path' in fields:
                    details.append('path='+fields['afc_path'])
                ui.end(failed,'failed',details=details,status_text='failed')
            board.close()
        progress("Stopped without another sign-in. No apps deleted. Any confirmed revocation is not undone.", file=sys.stderr)
        if ui.started():
            ui.styled("Error details", 'dim', file=sys.stderr)
        else:
            progress("Error details", file=sys.stderr)
        progress(safe_summary, file=sys.stderr)
        try:
            from mirsa_ashell.installer_report import report_once
            report_once(safe_summary, emit=lambda text:progress(_report_text(text),file=sys.stderr))
        except (Exception,KeyboardInterrupt):
            # Error reporting is best effort, never recursive and never a retry.
            pass
        sys.exit(1)
