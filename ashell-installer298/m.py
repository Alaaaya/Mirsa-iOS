# Mirsa a-Shell installer launcher (2.9.8 / 8.544.46). Pins the exact reviewed release; verifies SHA256 in memory before anything is written or run.
# OWNER: the three REPLACE_ values below are placeholders. Fill them from the output of
# ashell-installer298/build_payload.py after publishing bootstrap.py and the release JSON at an
# immutable commit. Until then this launcher refuses to run (see PLACEHOLDER check).
import contextlib, fcntl, hashlib, json, math, os, pathlib, runpy, secrets, stat, sys, time, urllib.request

os.environ["MIRSA_LANG"] = "ar"

COMMIT = "REPLACE_WITH_PUBLISHED_COMMIT_40HEX"  # was c027aed9ca662f2551421b5c9f138be5842fb4e6 (8.544.45 era)
BASE = "https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/" + COMMIT + "/ashell-port-installer/"
RELEASE_SHA256 = "REPLACE_WITH_SHA256_OF_review-release.json"
FILES = (
    ("mirsa-terminal-bootstrap.py", "bootstrap.py", "REPLACE_WITH_SHA256_OF_PATCHED_bootstrap.py"),
    ("mirsa-terminal-release.json", "review-release.json", RELEASE_SHA256),
)

COOLDOWN_SECONDS = 60
MAX_PINNED_FILE_BYTES = 1024 * 1024

MESSAGES = {
    "verify": {
        "ar": "فشل التحقق من ملفات المثبّت. ما شغّلت شي.",
        "en": "Installer file verification failed. Nothing was run.",
        "de": "Die Installationsdateien konnten nicht verifiziert werden. Nichts wurde ausgeführt.",
        "kmr": "Piştrastkirina pelên sazkirinê têk çû. Ti tişt nehat xebitandin.",
        "ckb": "پشتڕاستکردنەوەی پەڕگەکانی دامەزرێنەر سەرکەوتوو نەبوو. هیچ شتێک جێبەجێ نەکرا.",
    },
    "prepare": {
        "ar": "ما قدرت نزّل أو جهّز المثبّت بأمان. جرّب الأمر بنفسك بعد شوي.",
        "en": "The installer could not be downloaded or prepared safely. Run the command yourself again shortly.",
        "de": "Der Installer konnte nicht sicher geladen oder vorbereitet werden. Führe den Befehl später selbst erneut aus.",
        "kmr": "Sazker bi ewlehî nehat daxistin an amadekirin. Piştî demeke kurt fermanê xwe ji nû ve bimeşîne.",
        "ckb": "نەتوانرا دامەزرێنەر بە سەلامەتی دابەزێنرێت یان ئامادە بکرێت. دوای کەمێک خۆت فەرمانەکە دووبارە جێبەجێ بکە.",
    },
    "wait": {
        "ar": "استنى {seconds} ثانية قبل محاولة جديدة.",
        "en": "Wait {seconds} seconds before another attempt.",
        "de": "Warte vor einem neuen Versuch {seconds} Sekunden.",
        "kmr": "Berî hewldaneke din {seconds} çirkeyan bisekine.",
        "ckb": "پێش هەوڵێکی تر {seconds} چرکە چاوەڕێ بکە.",
    },
    "busy": {
        "ar": "في محاولة تثبيت شغّالة. سكّرها قبل ما تبدأ محاولة جديدة.",
        "en": "An installer is already running. Close it before starting another attempt.",
        "de": "Eine Installation läuft bereits. Beende sie vor einem neuen Versuch.",
        "kmr": "Sazkerek jixwe dixebite. Berî hewldaneke din wê bigire.",
        "ckb": "دامەزرێنەرێک هەر ئێستا کار دەکات. پێش هەوڵێکی تر دایبخە.",
    },
    "unsafe": {
        "ar": "ما قدرت أتحقق من حالة المحاولات بأمان. ما بدأت محاولة جديدة.",
        "en": "The attempt state could not be checked safely. No new attempt was started.",
        "de": "Der Versuchsstatus konnte nicht sicher geprüft werden. Kein neuer Versuch wurde gestartet.",
        "kmr": "Rewşa hewldanan bi ewlehî nehat kontrolkirin. Hewldaneke nû dest pê nekir.",
        "ckb": "نەتوانرا دۆخی هەوڵەکان بە سەلامەتی بپشکنرێت. هیچ هەوڵێکی نوێ دەستی پێ نەکرد.",
    },
}


def message(key, **values):
    raw = (os.environ.get("MIRSA_LANG") or os.environ.get("LC_ALL") or os.environ.get("LC_MESSAGES") or os.environ.get("LANG", "en")).lower().replace("_", "-").split(".")[0]
    lang = "ckb" if raw.startswith(("ckb", "sor")) else raw.split("-")[0]
    return MESSAGES[key].get(lang, MESSAGES[key]["en"]).format(**values)


def checked_state(fd):
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_nlink != 1:
        raise ValueError("Unsafe attempt state")
    raw = os.read(fd, 257)
    if not raw:
        return None
    if len(raw) > 256:
        raise ValueError("Oversized attempt state")
    last = json.loads(raw)["started"]
    if type(last) not in (int, float) or not math.isfinite(last) or last < 0:
        raise ValueError("Invalid attempt state")
    return last


def save_start(fd, now):
    data = json.dumps({"started": now}).encode("ascii")
    os.lseek(fd, 0, os.SEEK_SET)
    if os.write(fd, data) != len(data):
        raise OSError("Incomplete attempt state write")
    os.ftruncate(fd, len(data))
    os.fsync(fd)


@contextlib.contextmanager
def attempt_gate(docs, clock=time.time):
    """Persistent local throttle, not a server-side or cross-device quota."""
    root = docs / ".mirsa-web"
    fd = None
    try:
        if root.is_symlink():
            raise ValueError("Symlink state directory")
        root.mkdir(mode=0o700, exist_ok=True)
        info = root.stat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ValueError("Unsafe state directory")
        created = True
        try:
            fd = os.open(root / "attempt.json", os.O_CREAT | os.O_EXCL | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        except FileExistsError:
            created = False
            fd = os.open(root / "attempt.json", os.O_RDWR | os.O_NOFOLLOW)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit(message("busy")) from None
        last = checked_state(fd)
        now = clock()
        if last is None and not created:
            # Recover an interrupted first write without allowing an immediate retry.
            save_start(fd, now)
            last = now
        if last is not None:
            if last > now:
                # Restart the cooldown once if the device clock moved backwards.
                save_start(fd, now)
                last = now
            remaining = math.ceil(COOLDOWN_SECONDS - (now - last))
            if remaining > 0:
                raise SystemExit(message("wait", seconds=remaining))
        save_start(fd, now)
    except SystemExit:
        if fd is not None:
            os.close(fd)
            fd = None
        raise
    except (OSError, ValueError, KeyError, TypeError):
        if fd is not None:
            os.close(fd)
            fd = None
        raise SystemExit(message("unsafe")) from None
    try:
        yield
    finally:
        if fd is not None:
            os.close(fd)


PLACEHOLDER = "REPLACE_"
WRITTEN = tuple(name for name, _remote, _sha in FILES)


def remove_launcher_files():
    """The two verified launcher files are single-use; never leave them in Documents."""
    for name in WRITTEN:
        path = pathlib.Path(name)
        try:
            if path.is_symlink() or path.is_file():
                path.unlink()
        except OSError:
            pass


def launch():
    raise SystemExit("Legacy bundle-secret handoff is disabled. Use reviewed native-first layout2.")
    if PLACEHOLDER in COMMIT or any(PLACEHOLDER in sha for _n, _r, sha in FILES):
        sys.exit(message("verify"))
    blobs = []
    for name, remote, sha in FILES:
        with urllib.request.urlopen(BASE + remote, timeout=60) as response:
            data = response.read(MAX_PINNED_FILE_BYTES + 1)
        if len(data) > MAX_PINNED_FILE_BYTES or hashlib.sha256(data).hexdigest() != sha:
            sys.exit(message("verify"))
        blobs.append((name, data))
    for name, data in blobs:
        path = pathlib.Path(name)
        if path.is_symlink() or path.is_file():
            path.unlink()
        elif path.exists():
            sys.exit(message("unsafe"))
        path.write_bytes(data)
    sys.argv = [
        "mirsa-terminal-bootstrap.py", "--release", "mirsa-terminal-release.json",
        "--release-sha256", RELEASE_SHA256, "--install",
        "--attempt-id", "web-" + secrets.token_hex(4),
    ]
    try:
        runpy.run_path("mirsa-terminal-bootstrap.py", run_name="__main__")
    finally:
        remove_launcher_files()


def main():
    docs = pathlib.Path.home() / "Documents"
    if not docs.is_dir() or docs.is_symlink():
        raise SystemExit(message("unsafe"))
    os.chdir(docs)
    with attempt_gate(docs):
        try:
            launch()
        except (OSError, ValueError):
            raise SystemExit(message("prepare")) from None


if __name__ == "__main__":
    main()
