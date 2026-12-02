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
import socket

from .afc import AfcClient
from .errors import BoundaryError
from .install import INSTALL_SERVICE, InstallationProxyClient
from .lockdown import LOCKDOWN_SERVICE, LockdownClient
from .pairing import RemotePairingClient, RpPairingFile, RpPairingSocket
from .pliststream import PlistStream
from .rsd import RsdHandshake

AFC_SERVICE = "com.apple.afc"
DEFAULT_PAIRING_PORT = 0  # No fixed port; the wizard must supply it.
DEFAULT_TIMEOUT = 30.0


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

    def __init__(self, host, pairing_port, pairing_file, label="Mirsa"):
        self.host = host
        self.pairing_port = pairing_port
        self.pairing_file = pairing_file
        self.label = label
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
        sock = self._track(connect_tcp(self.host, self.pairing_port))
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
        tunnel = self._track(connect_tcp(self.host, self.tunnel_port))
        self.rsd = RsdHandshake(tunnel)
        lockdown_port = self.rsd.port(LOCKDOWN_SERVICE)
        lockdown_sock = self._track(connect_tcp(self.host, lockdown_port))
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
        sock = self._track(connect_tcp(self.host, port))
        return factory(PlistStream(sock)) if factory else sock

    # -- AFC + install -----------------------------------------------------
    def upload(self, local_path, device_path, progress=None):
        """Upload a local file into the AFC jail. Returns bytes written."""
        if self._afc is None:
            port, _ssl = self.lockdown.start_service(AFC_SERVICE)
            self._afc = AfcClient(self._track(connect_tcp(self.host, port)))
        return self._afc.upload(local_path, device_path, progress)

    def install(self, package_path, options=None, progress=None):
        """Install a package already in the AFC jail; waits for Complete."""
        if self._install is None:
            port, _ssl = self.lockdown.start_service(INSTALL_SERVICE)
            self._install = InstallationProxyClient(
                PlistStream(self._track(connect_tcp(self.host, port)))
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
