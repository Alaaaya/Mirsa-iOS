"""Installation proxy client — install / uninstall / lookup apps.

Original pure-Python implementation of the
com.apple.mobile.installation_proxy service. Grounded in the public
`idevice` 0.1.63 crate (`src/services/installation_proxy.rs`,
MIT/Apache-2.0) — read to learn the command shapes, written from
scratch here. No code copied.

Transport is a PlistStream (4-byte big-endian length + plist).
Install: {"Command": "Install", "ClientOptions": {...},
"PackagePath": "<path in the AFC jail>"}. The device then streams
status dictionaries; progress arrives as PercentComplete and the
install is done when a dictionary carries Status == "Complete".
An Error key (or a Status that is not Complete) fails the install.
"""
from .errors import BoundaryError

INSTALL_SERVICE = "com.apple.mobile.installation_proxy"


class InstallationProxyClient:
    """installation_proxy over a PlistStream."""

    def __init__(self, stream):
        self.stream = stream

    def _watch_completion(self, progress=None):
        while True:
            response = self.stream.recv()
            if "Error" in response:
                raise BoundaryError(
                    "Install failed: %s" % (response.get("ErrorDescription") or response.get("Error"))
                )
            status = response.get("Status")
            if progress is not None and "PercentComplete" in response:
                try:
                    progress(int(response["PercentComplete"]))
                except (TypeError, ValueError):
                    pass
            if status == "Complete":
                return response
            if status not in (None, "Install", "PreflightingInstall", "VerifyingApplication",
                              "CreatingStagingDirectory", "ExtractingPackage",
                              "InspectingPackage", "TakingInstallLock", "PreflightingApplication",
                              "Installing", "FinishingInstall", "WaitingForAppToLaunch"):
                raise BoundaryError("Install failed with status: %s" % status)

    def install(self, package_path, options=None, progress=None):
        """Install the .ipa at `package_path` (inside the AFC jail)."""
        command = {
            "Command": "Install",
            "ClientOptions": dict(options) if options else {},
            "PackagePath": package_path,
        }
        self.stream.send(command)
        return self._watch_completion(progress)

    def upgrade(self, package_path, options=None, progress=None):
        command = {
            "Command": "Upgrade",
            "ClientOptions": dict(options) if options else {},
            "PackagePath": package_path,
        }
        self.stream.send(command)
        return self._watch_completion(progress)

    def uninstall(self, bundle_id, options=None, progress=None):
        command = {
            "Command": "Uninstall",
            "ClientOptions": dict(options) if options else {},
            "ApplicationIdentifier": bundle_id,
        }
        self.stream.send(command)
        return self._watch_completion(progress)

    def lookup(self, bundle_ids=None, options=None):
        command = {"Command": "Lookup", "ClientOptions": dict(options) if options else {}}
        if bundle_ids:
            command["ApplicationIdentifier"] = list(bundle_ids)
        return self.stream.request(command)

    def check_capabilities_match(self, capabilities, options=None):
        command = {
            "Command": "CheckCapabilitiesMatch",
            "ClientOptions": dict(options) if options else {},
            "Capabilities": capabilities,
        }
        return self.stream.request(command)
