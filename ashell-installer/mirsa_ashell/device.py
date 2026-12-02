"""Device session: pairing -> tunnel -> RSD -> lockdown -> AFC -> install.

Original pure-Python orchestration of the full install flow on an
iPhone reached over LocalDevVPN. Grounded in the public `idevice`
0.1.63 crate (remote_pairing, services/rsd.rs, services/lockdown.rs,
services/afc, services/installation_proxy.rs, MIT/Apache-2.0) — read
to learn the flow, written from scratch here. No code copied.

Flow:
  1. TCP to the device's pairing port -> RpPairingSocket ->
     RemotePairingClient.connect (pair-verify with the saved record,
     or a fresh SRP pair with the PIN the user reads off the phone).
  2. createListener -> a tunnel port on the device.
  3. TCP to the tunnel port -> RSD handshake (RemoteXPC) -> service list.
  4. TCP to the lockdown-remote-trusted port -> RSD checkin ->
     LockdownClient: GetValue (UDID, ProductVersion, ...) and
     StartService for AFC + installation_proxy.
  5. TCP to the AFC port -> AfcClient.upload the .ipa into the jail.
  6. TCP to the installation_proxy port -> install the package path
     and wait for the Complete status.

The pairing port is not fixed — the device advertises it over mDNS
(_remotepairing._tcp); the wizard asks for it (or the device IP, and
the user confirms the port). Defaults are only a starting point.
"""
import json
import socket
from pathlib import Path

from .afc import AfcClient
from .errors import BoundaryError
from .install import INSTALL_SERVICE, InstallationProxyClient
from .lockdown import LOCKDOWN_SERVICE, LockdownClient
from .mdns import discover_pairing_ports as _mdns_ports
from .pairing import RemotePairingClient, RpPairingFile, RpPairingSocket
from .pliststream import PlistStream
from .rsd import RsdHandshake

AFC_SERVICE = "com.apple.afc"
DEFAULT_PAIRING_PORT = 0  # No fixed port; the wizard must supply it.
DEFAULT_TIMEOUT = 30.0

# Where the last working device address is remembered, so the wizard
# can reconnect without asking. The primary file lives next to the
# pairing file in the wizard's private dir; the fallback is the
# session dir (~/.mirsa-installer), where the wizard's own pairing
# instructions used to tell the user to save the pairing file.
DEVICE_JSON_NAME = "device.json"


def _device_json_paths(private_dir):
    paths = []
    if private_dir is not None:
        paths.append(Path(private_dir) / DEVICE_JSON_NAME)
    paths.append(Path.home() / ".mirsa-installer" / DEVICE_JSON_NAME)
    seen = []
    for path in paths:
        if path not in seen:
            seen.append(path)
    return seen


def load_saved_device(private_dir):
    """The last working {host, pairing_port, udid}, or None.

    Reads the first device.json that parses; a stale or corrupt file is
    ignored (the caller then discovers the port another way).
    """
    for path in _device_json_paths(private_dir):
        try:
            value = json.loads(path.read_text())
        except Exception:
            continue
        if not isinstance(value, dict):
            continue
        host = value.get("host")
        port = value.get("pairing_port")
        if (isinstance(host, str) and host
                and type(port) is int and 0 < port < 65536):
            return {"host": host, "pairing_port": port,
                    "udid": value.get("udid") if isinstance(value.get("udid"), str) else None}
    return None


def save_device(private_dir, host, pairing_port, udid=None):
    """Remember a working device address for the next run (best-effort)."""
    try:
        path = _device_json_paths(private_dir)[0]
        path.parent.mkdir(parents=True, exist_ok=True)
        value = {"host": host, "pairing_port": pairing_port}
        if udid:
            value["udid"] = udid
        path.write_text(json.dumps(value))
    except Exception:
        pass


def find_pairing_file(private_dir):
    """The pairing file, wherever the user saved it.

    Primary: the wizard's private dir (next to the downloaded IPA).
    Fallback: ~/.mirsa-installer/ — the path the wizard's own pairing
    instructions used to print. Returns a Path, or None.
    """
    candidates = []
    if private_dir is not None:
        candidates.append(Path(private_dir) / "pairing.plist")
    candidates.append(Path.home() / ".mirsa-installer" / "pairing.plist")
    for candidate in candidates:
        try:
            if candidate.is_file():
                return candidate
        except Exception:
            continue
    return None


def discover_pairing_ports(saved=None, mdns_timeout=5.0):
    """Candidate pairing ports, best first: the saved port, then mDNS.

    `saved` is the port from device.json (or None). mDNS supplies the
    ports the device advertises right now; a device that is not
    advertising (tunnel down) yields none. Never raises.
    """
    candidates = []
    if type(saved) is int and 0 < saved < 65536:
        candidates.append(saved)
    try:
        for port in _mdns_ports(timeout=mdns_timeout):
            if port not in candidates:
                candidates.append(port)
    except Exception:
        pass
    return candidates


def connect_tcp(host, port, timeout=DEFAULT_TIMEOUT):
    """Open a TCP connection to the device. Raises BoundaryError on failure."""
    if not host or not isinstance(port, int) or not 0 < port < 65536:
        raise BoundaryError("Invalid device address")
    try:
        sock = socket.create_connection((host, port), timeout=timeout)
    except (OSError, socket.timeout) as exc:
        raise BoundaryError("Cannot reach device at %s:%d" % (host, port)) from exc
    sock.settimeout(timeout)
    return sock


class DeviceSession:
    """One install session against a device reached over LocalDevVPN.

    Holds the pairing record, the tunnel, and the service clients.
    Call `pair()` first, then `open_services()`, then `upload()` /
    `install()`. `close()` releases every socket.
    """

    def __init__(self, host, pairing_port, pairing_file, label="Mirsa",
                 timeout=DEFAULT_TIMEOUT):
        self.host = host
        self.pairing_port = pairing_port
        self.pairing_file = pairing_file
        self.label = label
        self.timeout = timeout
        self._sockets = []
        self.pairing = None
        self.tunnel_port = None
        self.rsd = None
        self.lockdown = None
        self.udid = None
        self._afc = None
        self._install = None

    def _track(self, sock):
        self._sockets.append(sock)
        return sock

    def close(self):
        for sock in self._sockets:
            try:
                sock.close()
            except OSError:
                pass
        self._sockets = []

    # -- pairing + tunnel ----------------------------------------------
    def pair(self, pin_callback):
        """Pair (verify the saved record, or fresh SRP pair) and open a tunnel."""
        if not isinstance(self.pairing_file, RpPairingFile):
            raise BoundaryError("A pairing file is required")
        sock = self._track(connect_tcp(self.host, self.pairing_port, timeout=self.timeout))
        provider = RpPairingSocket(sock)
        self.pairing = RemotePairingClient(provider, self.label)
        self.pairing.connect(self.pairing_file, pin_callback)
        self.tunnel_port = self.pairing.create_tcp_listener()
        return self.tunnel_port

    # -- RSD + lockdown --------------------------------------------------
    def open_services(self):
        """RSD handshake on the tunnel, then lockdown (checkin + values)."""
        if self.tunnel_port is None:
            raise BoundaryError("Pair first — no tunnel is open")
        tunnel = self._track(connect_tcp(self.host, self.tunnel_port, timeout=self.timeout))
        self.rsd = RsdHandshake(tunnel)
        lockdown_port = self.rsd.port(LOCKDOWN_SERVICE)
        lockdown_sock = self._track(connect_tcp(self.host, lockdown_port, timeout=self.timeout))
        self.lockdown = LockdownClient(PlistStream(lockdown_sock), self.label)
        self.lockdown.rsd_checkin()
        self.udid = self.lockdown.get_value("UniqueDeviceID")
        return self.udid

    def device_value(self, key, domain=None):
        if self.lockdown is None:
            raise BoundaryError("Open services first")
        return self.lockdown.get_value(key, domain)

    def _service_client(self, service_name, factory):
        if self.lockdown is None:
            raise BoundaryError("Open services first")
        port, _ssl = self.lockdown.start_service(service_name)
        sock = self._track(connect_tcp(self.host, port, timeout=self.timeout))
        return factory(PlistStream(sock)) if factory else sock

    # -- AFC + install -----------------------------------------------------
    def upload(self, local_path, device_path, progress=None):
        """Upload a local file into the AFC jail. Returns bytes written."""
        if self._afc is None:
            port, _ssl = self.lockdown.start_service(AFC_SERVICE)
            self._afc = AfcClient(self._track(connect_tcp(self.host, port, timeout=self.timeout)))
        return self._afc.upload(local_path, device_path, progress)

    def install(self, package_path, options=None, progress=None):
        """Install a package already in the AFC jail; waits for Complete."""
        if self._install is None:
            port, _ssl = self.lockdown.start_service(INSTALL_SERVICE)
            self._install = InstallationProxyClient(
                PlistStream(self._track(connect_tcp(self.host, port, timeout=self.timeout)))
            )
        return self._install.install(package_path, options, progress)

    def install_ipa(self, local_ipa_path, device_path=None, options=None,
                    upload_progress=None, install_progress=None):
        """Full flow: upload the .ipa, then install it. Returns the
        install completion dictionary. `device_path` defaults to
        /PublicStaging/<basename> inside the AFC jail."""
        import os

        if device_path is None:
            device_path = "/PublicStaging/" + os.path.basename(local_ipa_path)
        self.upload(local_ipa_path, device_path, upload_progress)
        return self.install(device_path, options, install_progress)


def load_pairing_file(path):
    return RpPairingFile.load(path)


def new_pairing_file(sending_host):
    from .pairing import generate_pairing_file

    return generate_pairing_file(sending_host)
