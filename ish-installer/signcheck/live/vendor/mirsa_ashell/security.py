"""Small private state store. Apple passwords are never part of its schema."""
import json
import os
import stat
import tempfile
from contextlib import contextmanager
from pathlib import Path
from .errors import BoundaryError

ALLOWED = {"schema", "account_id", "gs_token", "developer_token", "anisette", "identity"}
IDENTITY = {"team_id", "certificate_sha256", "device_udid", "bundle_ids"}


def no_symlink_path(path):
    path = Path(os.path.abspath(path))
    for part in [*reversed(path.parents), path]:
        if part.is_symlink():
            raise BoundaryError("Symlink in private path")
    return path


class StateStore:
    """An app-sandbox file, NOT a Keychain or encrypted against device backups.

    Local attacker controlling this process/user is outside this boundary.
    Never expose Documents state via Files/Share. Do not copy to public folders.
    """
    def __init__(self, directory=None):
        self.path = no_symlink_path(directory or Path.home().resolve() / "Documents" / ".mirsa-installer")
        self.path.mkdir(mode=0o700, parents=True, exist_ok=True)
        st = self.path.stat()
        if not stat.S_ISDIR(st.st_mode) or st.st_mode & 0o077 or st.st_uid != os.getuid():
            raise BoundaryError("Private directory must be owned by this user with mode 0700")

    @contextmanager
    def locked(self):
        import fcntl
        fd = os.open(self.path / ".lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        try:
            if os.fstat(fd).st_mode & 0o077:
                raise BoundaryError("Insecure lock permissions")
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError as exc:
                raise BoundaryError("Another installer is using private state") from exc
            yield self
        finally:
            os.close(fd)

    def load(self):
        p = self.path / "state.json"
        try:
            fd = os.open(p, os.O_RDONLY | os.O_NOFOLLOW)
        except FileNotFoundError:
            return {"schema": 1}
        with os.fdopen(fd, "rb") as f:
            st = os.fstat(f.fileno())
            if not stat.S_ISREG(st.st_mode) or st.st_mode & 0o077 or st.st_uid != os.getuid():
                raise BoundaryError("Insecure state file")
            blob = f.read(1024 * 1024 + 1)
        if len(blob) > 1024 * 1024:
            raise BoundaryError("State is too large")
        value = json.loads(blob)
        self.validate(value)
        return value

    @staticmethod
    def validate(value):
        if not isinstance(value, dict) or set(value) - ALLOWED or value.get("schema") != 1:
            raise BoundaryError("Unsupported private state schema")
        # Token and anisette objects can only be serialized by explicitly reviewed code.
        for k in ("account_id", "gs_token", "developer_token"):
            if k in value and (not isinstance(value[k], str) or len(value[k]) > 65536):
                raise BoundaryError("Invalid token state")
        if "anisette" in value:
            a = value["anisette"]
            if not isinstance(a, dict) or set(a) - {"server", "identifier", "adi_pb", "consented_at"}:
                raise BoundaryError("Invalid anisette state")
            if any(not isinstance(v, str) for v in a.values()):
                raise BoundaryError("Invalid anisette value")
        if "identity" in value:
            i = value["identity"]
            if not isinstance(i, dict) or set(i) != IDENTITY:
                raise BoundaryError("Incomplete signing identity")
            if any(not isinstance(i[k], str) or not i[k] for k in IDENTITY - {"bundle_ids"}):
                raise BoundaryError("Invalid identity field")
            if not isinstance(i["bundle_ids"], dict) or not i["bundle_ids"] or any(
                not isinstance(k, str) or not isinstance(v, str) or not k or not v
                for k, v in i["bundle_ids"].items()
            ):
                raise BoundaryError("Invalid app identity mapping")

    def save(self, value):
        self.validate(value)
        prior = self.load()
        if "identity" in prior and prior["identity"] != value.get("identity"):
            raise BoundaryError("Refresh must preserve team, certificate, UDID and bundle IDs")
        if prior.get("account_id") and prior["account_id"] != value.get("account_id"):
            raise BoundaryError("Account change requires a separate explicit identity migration")
        fd, name = tempfile.mkstemp(prefix=".state-", dir=self.path)
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(json.dumps(value, sort_keys=True).encode())
                f.flush()
                os.fsync(f.fileno())
            os.replace(name, self.path / "state.json")
        finally:
            if os.path.exists(name):
                os.unlink(name)
