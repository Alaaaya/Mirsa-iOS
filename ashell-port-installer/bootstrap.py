"""Pinned download-only preparation and explicit one-attempt a-Shell entry point."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit
from urllib.request import Request, HTTPRedirectHandler, HTTPSHandler, ProxyHandler, build_opener
import zipfile
from contextlib import contextmanager

MAX_PACKAGE = 16 * 1024 * 1024
MAX_EXPANDED = 40 * 1024 * 1024
MAX_IPA = 80 * 1024 * 1024
HEX = re.compile(r"[0-9a-f]{64}")
COMMIT = re.compile(r"[0-9a-f]{40}")
ATTEMPT = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,95}")
_DIAG_ENDPOINT = "https://stupendously-permissively-tender-binturong.kitten.space/public/installer-diagnostic"


class BootstrapError(Exception):
    """Only fixed local vocabulary is printed for bootstrap failures."""


def line(text):
    print("\033[38;5;141m  MIRSA\033[0m  " + text, flush=True)


def private_dir(path):
    path = Path(os.path.abspath(path))
    for parent in [*reversed(path.parents), path]:
        if parent.is_symlink():
            raise BootstrapError("Unsafe private directory")
    path.mkdir(parents=True, mode=0o700, exist_ok=True)
    info = path.stat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise BootstrapError("Private directory permissions must be 0700")
    return path


@contextmanager
def locked(root):
    import fcntl
    fd = os.open(root / ".bootstrap-lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077 or info.st_uid != os.getuid():
            raise BootstrapError("Unsafe bootstrap lock")
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise BootstrapError("Another Mirsa installer is active") from None
        yield
    finally:
        os.close(fd)


def digest(path, limit):
    path = Path(path)
    if path.is_symlink():
        raise BootstrapError("Symlink rejected")
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    h = hashlib.sha256()
    size = 0
    with os.fdopen(fd, "rb") as source:
        if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
            raise BootstrapError("Expected regular file")
        for block in iter(lambda: source.read(65536), b""):
            size += len(block)
            if size > limit:
                raise BootstrapError("File exceeds size limit")
            h.update(block)
    return h.hexdigest()


def private_create(path, content):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as out:
        out.write(content)
        out.flush()
        os.fsync(out.fileno())


def safe_remove_tree(root):
    """Local owned extraction directories only; no dir_fd or symlink traversal."""
    root = Path(root)
    if root.is_symlink():
        root.unlink()
        return
    if not root.exists():
        return
    for base, dirs, files in os.walk(root, topdown=False, followlinks=False):
        for name in files:
            (Path(base) / name).unlink()
        for name in dirs:
            path = Path(base) / name
            path.unlink() if path.is_symlink() else path.rmdir()
    root.rmdir()


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def opener():
    return build_opener(ProxyHandler({}), NoRedirect(), HTTPSHandler())


def raw_url(url):
    try:
        u = urlsplit(url)
        parts = u.path.split("/")
        valid = (u.scheme == "https" and u.netloc == "raw.githubusercontent.com"
                 and not u.query and not u.fragment
                 and len(parts) >= 5 and parts[1:3] == ["Alaaaya", "Mirsa-iOS"]
                 and COMMIT.fullmatch(parts[3])
                 and all(p and p not in (".", "..") and re.fullmatch(r"[A-Za-z0-9_.-]+", p)
                         for p in parts[4:]))
    except (TypeError, ValueError):
        valid = False
    if not valid:
        raise BootstrapError("Expected immutable Mirsa download URL")
    return url


def download(url, target, expected, limit, label, http=None, clock=time.monotonic):
    """Exactly one HTTPS GET. No redirects, proxy, mirror or retry."""
    raw_url(url)
    if not isinstance(expected, str) or not HEX.fullmatch(expected):
        raise BootstrapError("Invalid download digest")
    target = Path(target)
    if target.exists():
        if digest(target, limit) == expected:
            line(label + " verified from cache")
            return target
        raise BootstrapError("Cached file does not match pinned digest")
    fd, temporary = tempfile.mkstemp(prefix=".download-", dir=target.parent)
    until = clock() + 180
    h, count, last = hashlib.sha256(), 0, -1
    try:
        req = Request(url, headers={"User-Agent": "Mirsa-aShell-Installer/1", "Accept-Encoding": "identity"})
        with os.fdopen(fd, "wb") as out, (http or opener()).open(req, timeout=30) as response:
            if response.status != 200:
                raise BootstrapError("Download did not return a complete file")
            if response.headers.get("Content-Encoding", "identity") != "identity":
                raise BootstrapError("Unexpected download encoding")
            length = response.headers.get("Content-Length")
            if length is not None and (not length.isdigit() or int(length) > limit):
                raise BootstrapError("Download exceeds size limit")
            total = int(length) if length is not None else None
            line(label + " downloading")
            while True:
                if clock() >= until:
                    raise BootstrapError("Download deadline exceeded")
                block = response.read1(65536)
                if clock() >= until:
                    raise BootstrapError("Download deadline exceeded")
                if not block:
                    break
                count += len(block)
                if count > limit:
                    raise BootstrapError("Download exceeds size limit")
                h.update(block)
                out.write(block)
                if total:
                    percent = min(100, count * 100 // total)
                    if percent // 5 != last:
                        last = percent // 5
                        print("\r\033[38;5;141m  [" + "#" * (percent // 5) + "." * (20 - percent // 5)
                              + "] " + str(percent) + "%\033[0m", end="", flush=True)
            if total is not None and count != total:
                raise BootstrapError("Download length mismatch")
            if h.hexdigest() != expected:
                raise BootstrapError("Download digest mismatch")
            out.flush()
            os.fsync(out.fileno())
        os.replace(temporary, target)
        print(flush=True)
        line(label + " verified")
        return target
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def load_release(path, expected):
    if not HEX.fullmatch(expected or "") or digest(path, 16384) != expected:
        raise BootstrapError("Release descriptor digest mismatch")
    value = json.loads(Path(path).read_text())
    fields = {"schema", "source_commit", "package_url", "package_sha256", "ipa_url", "ipa_sha256"}
    if type(value) is not dict or set(value) != fields or type(value["schema"]) is not int or value["schema"] != 1:
        raise BootstrapError("Invalid release descriptor")
    if not COMMIT.fullmatch(value["source_commit"]):
        raise BootstrapError("Invalid source revision")
    for prefix in ("package", "ipa"):
        raw_url(value[prefix + "_url"])
        if not HEX.fullmatch(value[prefix + "_sha256"]):
            raise BootstrapError("Invalid release file digest")
    return value


def verify_manifest(root):
    root = Path(root)
    path = root / "manifest.json"
    if path.is_symlink() or path.stat().st_size > 4 * 1024 * 1024:
        raise BootstrapError("Invalid package manifest")
    content = json.loads(path.read_text())
    entries = content.get("files") if type(content) is dict else None
    if type(entries) is not dict or not entries or len(entries) > 4000:
        raise BootstrapError("Invalid package inventory")
    actual = set()
    for base, dirs, files in os.walk(root, followlinks=False):
        for name in dirs + files:
            candidate = Path(base) / name
            if candidate.is_symlink():
                raise BootstrapError("Symlink in package")
        for name in files:
            rel = (Path(base) / name).relative_to(root).as_posix()
            if "__pycache__" not in PurePosixPath(rel).parts and rel != "manifest.json":
                actual.add(rel)
    if actual != set(entries):
        raise BootstrapError("Package inventory mismatch")
    for name, sha in entries.items():
        parts = PurePosixPath(name)
        if (not name or "\\" in name or parts.is_absolute() or ".." in parts.parts
                or parts.as_posix() != name or not HEX.fullmatch(sha or "")):
            raise BootstrapError("Invalid package path")
        if digest(root / name, MAX_EXPANDED) != sha:
            raise BootstrapError("Package file digest mismatch")
    for required in ("app/run.py", "device_transport/__init__.py"):
        if required not in entries:
            raise BootstrapError("Missing required package source")


def extract(archive, destination):
    """Bounded, duplicate-free, regular-file-only extraction of pinned package."""
    destination = private_dir(destination)
    stage = Path(tempfile.mkdtemp(prefix=".extract-", dir=destination))
    try:
        with zipfile.ZipFile(archive) as z:
            entries = z.infolist()
            if len(entries) > 4000:
                raise BootstrapError("Too many package entries")
            names, total = set(), 0
            for entry in entries:
                name = entry.filename
                parts = PurePosixPath(name)
                kind = stat.S_IFMT(entry.external_attr >> 16)
                total += entry.file_size
                if (not name or "\\" in name or parts.is_absolute() or ".." in parts.parts
                        or parts.as_posix() != name or name.casefold() in names
                        or entry.is_dir() or kind not in (0, stat.S_IFREG)
                        or entry.flag_bits & 1 or total > MAX_EXPANDED):
                    raise BootstrapError("Unsafe package archive")
                names.add(name.casefold())
                target = stage / name
                target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                private_create(target, z.read(entry))
        verify_manifest(stage)
        return stage
    except BaseException:
        safe_remove_tree(stage)
        raise


def report_bootstrap(commit, stage="dependency-preflight", local_class="OSError"):
    """One fixed-schema POST only, no package import or exception-body logging."""
    if not isinstance(commit, str) or not COMMIT.fullmatch(commit):
        return False
    body = json.dumps({"installer_commit": commit, "stage": "launcher",
                       "substage": stage, "local_class": local_class},
                      sort_keys=True, separators=(",", ":")).encode("ascii")
    try:
        req = Request(_DIAG_ENDPOINT, data=body, method="POST",
                      headers={"Content-Type": "application/json", "User-Agent": "Mirsa-Installer-Diagnostic/1"})
        with opener().open(req, timeout=5) as response:
            if response.status != 202 or response.headers.get_content_type() != "application/json":
                return False
            raw = response.read(4097)
        ack = json.loads(raw)
        return (len(raw) <= 4096 and type(ack) is dict
                and set(ack) == {"accepted", "eventId", "replayed"}
                and ack["accepted"] is True and type(ack["replayed"]) is bool
                and ack["eventId"] == "ins_" + hashlib.sha256(body).hexdigest())
    except (Exception, KeyboardInterrupt):
        return False


def dependency_check():
    if sys.version_info < (3, 9):
        raise BootstrapError("Python 3.9 or newer required")
    from cryptography.hazmat.primitives.asymmetric import ed25519, x25519
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
    # Imports only. This is not device pairing or authentication.
    import fcntl
    return ed25519, x25519, ChaCha20Poly1305, fcntl


def launch_pairing_page(session):
    """Exact a-Shell builtin on its main command context, never shell=True."""
    url = session.launch_url()
    # The URL is an ephemeral capability generated by our loopback server.
    # It never appears in terminal output, diagnostics, or exception bodies.
    if not re.fullmatch(r"http://127\.0\.0\.1:[0-9]{1,5}/k/[A-Za-z0-9_-]{24,96}/", url):
        raise BootstrapError("Invalid local pairing page")
    try:
        result = subprocess.run(["internalbrowser", url], stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, timeout=10, check=False)
    except (OSError, subprocess.SubprocessError):
        raise BootstrapError("Could not open the local pairing page") from None
    if result.returncode != 0:
        raise BootstrapError("Could not open the local pairing page")


def run_device_action(args, release, root, cache):
    """Arm keepalive before any pairing, sign-in or device operation."""
    from device_transport.keepalive import BackgroundSession, BackgroundError
    from device_transport.local_network import prepare_local_network, LocalNetworkError
    session = None
    try:
        network = prepare_local_network(on_line=line)
        session = BackgroundSession(mode="pair" if args.pair else "install", on_line=line)
        session.start()
        if args.pair:
            launch_pairing_page(session)
        session.wait_ready()
        session.require_active()
        if args.pair:
            from device_transport import pair
            line("خطوة أساسية لظهور Pair with Mirsa، خلّي النافذة العائمة شغّالة وطفّي الـWi-Fi وشغّله، "
                 "واستنى يرجع يتصل. إذا بيانات الهاتف شغّالة، فعّل وضع الطيران واطفيه بدل هالخطوة، "
                 "وتأكد رجع اتصال الـWi-Fi وLocalDevVPN. "
                 "بعدين افتح الإعدادات ثم الخصوصية والأمان ثم وضع المطوّر، واضغط Pair with Mirsa. "
                 "الكود بيظهر بالنافذة العائمة بعد الضغط، مو قبل.")
            def emit_code(pin):
                if type(pin) is not str or not re.fullmatch(r"[0-9]{6}", pin):
                    raise BootstrapError("Invalid local pairing code")
                session.require_active()
                session.set_pin(pin)
            pair(root, emit_code=emit_code, on_event=lambda kind, value: None,
                 net_info=network, check_active=session.require_active)
            session.set_status("Paired")
            line("Authenticated pairing saved privately. No install was started.")
        else:
            ipa = download(release["ipa_url"], cache / (release["ipa_sha256"] + ".ipa"),
                           release["ipa_sha256"], MAX_IPA, "Mirsa app")
            from app.run import run_installer
            # Keep prompts in the terminal. The install keeper must not open
            # a browser or depend on PiP staying open over those prompts.
            session.require_active()
            run_installer(ipa, root, args.attempt_id, background_check=session.require_active)
            session.set_status("Finished")
        session.finish()
    except (BackgroundError, LocalNetworkError) as exc:
        # These classes have locally defined constant messages, never remote
        # response text, addresses, pairing keys or account information.
        line(exc.user_message)
        raise BootstrapError("Background or local-network preparation stopped. No automatic retry.") from None
    finally:
        if session is not None:
            session.close()


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description="Mirsa a-Shell preparation. Device actions require explicit approval.")
    parser.add_argument("--release", required=True, type=Path)
    parser.add_argument("--release-sha256", required=True)
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--prepare", action="store_true")
    action.add_argument("--pair", action="store_true")
    action.add_argument("--install", action="store_true")
    parser.add_argument("--attempt-id")
    return parser.parse_args(argv)


def main(argv=None):
    args = parse_args(argv)
    release = None
    code = None
    action_started = False
    phase = "dependency-preflight"
    try:
        release = load_release(args.release, args.release_sha256)
        if os.environ.get("TERM_PROGRAM") != "a-Shell":
            raise BootstrapError("Open a-Shell for this installer")
        dependency_check()
        if (args.pair or args.install) and not ATTEMPT.fullmatch(args.attempt_id or ""):
            raise BootstrapError("An explicitly approved attempt identifier is required")
        if not (args.pair or args.install) and args.attempt_id:
            raise BootstrapError("Attempt identifier is valid only for an approved pair or install")
        docs = Path.home().resolve(strict=True) / "Documents"
        if docs.is_symlink() or not docs.is_dir():
            raise BootstrapError("Local a-Shell Documents directory unavailable")
        root = private_dir(docs / ".mirsa-ashell-port")
        line("a-Shell native Python")
        with locked(root):
            if args.pair or args.install:
                attempts = private_dir(root / "attempts")
                private_create(attempts / (args.attempt_id + ".bootstrap"),
                               b"Attempt consumed. No automatic retry. Outcome may be unknown.\n")
            cache = private_dir(root / "downloads")
            phase = "payload-download"
            archive = download(release["package_url"], cache / (release["package_sha256"] + ".zip"),
                               release["package_sha256"], MAX_PACKAGE, "Installer package")
            phase = "payload-extraction"
            code = extract(archive, private_dir(root / "runtime"))
            if not args.pair and not args.install:
                line("Download and integrity checks finished. No device connection or sign-in.")
                return 0
            action_started = True
            sys.dont_write_bytecode = True
            sys.path[:0] = [str(code / "app" / "vendor"), str(code / "app"), str(code)]
            os.environ["MIRSA_INSTALLER_COMMIT"] = release["source_commit"]
            phase = "dependency-preflight"
            run_device_action(args, release, root, cache)
            return 0
    except (Exception, KeyboardInterrupt) as exc:
        # Never echo arbitrary exceptions, HTTP bodies, identities or filesystem paths.
        if type(exc).__name__ == "InstallerStopped":
            return 1  # The application already emitted and reported its safe summary once.
        safe = str(exc) if isinstance(exc, BootstrapError) else "Installer stopped safely"
        line("\033[31m" + safe + "\033[0m")
        reason = getattr(exc, "reason", "")
        if reason in ("re-pair-required", "pairing-record-peer-key", "missing-peer-key"):
            line("Saved device identity is missing. Explicit re-pairing is required. No automatic retry.")
        line("Stopped. No apps deleted. No automatic retry.")
        # Preparation errors are reported too, but never invent an acknowledged delivery.
        if release:
            accepted = report_bootstrap(release["source_commit"], phase)
            line("Diagnostic report delivered." if accepted else "Diagnostic report could not be delivered automatically.")
        return 130 if isinstance(exc, KeyboardInterrupt) else 1
    finally:
        if code is not None:
            try:
                safe_remove_tree(code)
            except OSError:
                line("Temporary program cleanup was not completed. Private signing state was kept.")


if __name__ == "__main__":
    raise SystemExit(main())
