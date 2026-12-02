"""Remote Service Discovery (RSD) handshake over a tunnel connection.

Original pure-Python implementation of the RSD handshake used to list
the services a device offers over a RemoteXPC tunnel. Grounded in the
public `idevice` 0.1.63 crate (`src/services/rsd.rs`, MIT/Apache-2.0)
— read to learn the flow, written from scratch here. No code copied.

Flow: RemoteXPC handshake on the tunnel socket, send the device
handshake, read the root reply. It carries a `Services` dictionary:
name -> {Entitlement, Port (string), Properties{UsesRemoteXPC,
Features, ServiceVersion}}, plus MessagingProtocolVersion, UUID and
Properties. A service is reached by opening a fresh TCP connection
to its advertised port.
"""
from .errors import BoundaryError
from .remotexpc import RemoteXpcClient


class RsdService:
    def __init__(self, name, entitlement, port, uses_remote_xpc, features, service_version):
        self.name = name
        self.entitlement = entitlement
        self.port = port
        self.uses_remote_xpc = uses_remote_xpc
        self.features = features
        self.service_version = service_version


class RsdHandshake:
    """RSD handshake over a connected tunnel socket. Reads the service list."""

    def __init__(self, sock):
        client = RemoteXpcClient(sock)
        client.do_handshake()
        client.send_device_handshake()
        data = client.recv_root()
        if not isinstance(data, dict):
            raise BoundaryError("RSD handshake reply is not a dictionary")
        services_raw = data.get("Services")
        if not isinstance(services_raw, dict):
            raise BoundaryError("RSD handshake has no Services")
        self.services = {}
        for name, service in services_raw.items():
            if not isinstance(service, dict):
                continue
            entitlement = service.get("Entitlement")
            port_raw = service.get("Port")
            if not isinstance(entitlement, str):
                continue
            try:
                port = int(port_raw)
            except (TypeError, ValueError):
                continue
            if not 0 < port < 65536:
                continue
            props = service.get("Properties") or {}
            if not isinstance(props, dict):
                props = {}
            features = props.get("Features")
            if not isinstance(features, list):
                features = None
            service_version = props.get("ServiceVersion")
            if not isinstance(service_version, int):
                service_version = None
            self.services[name] = RsdService(
                name,
                entitlement,
                port,
                bool(props.get("UsesRemoteXPC", False)),
                features,
                service_version,
            )
        version = data.get("MessagingProtocolVersion")
        if not isinstance(version, int):
            raise BoundaryError("RSD handshake has no MessagingProtocolVersion")
        self.protocol_version = version
        uuid_value = data.get("UUID")
        if not isinstance(uuid_value, str):
            raise BoundaryError("RSD handshake has no UUID")
        self.uuid = uuid_value
        properties = data.get("Properties")
        self.properties = properties if isinstance(properties, dict) else {}

    def service(self, name):
        service = self.services.get(name)
        if service is None:
            raise BoundaryError("RSD service not found: %s" % name)
        return service

    def port(self, name):
        return self.service(name).port
