"""Versioned fixed native-helper failure grammar, never arbitrary stderr."""
import re
from .errors import BoundaryError
SUBSTAGES = frozenset(('install-connection','install-total','install-validate','install-service',
    'install-proxy-connect','install-proxy-checkin','install-preflight','afc-connect','afc-checkin',
    'afc-staging','afc-read-local','afc-open','afc-write','afc-close','install-request','install-status',
    'install-confirm','afc-cleanup','install-helper'))
CLASSES = frozenset(('OperationError','TimeoutError','UnexpectedEOF','TransportError',
    'MalformedResponse','ResponseLimit','DeviceInstallError','LocalValidationError','ConnectionError',
    'MissingService','UnsupportedService','IsolationError','IncompleteInstall','HelperExit','UnsupportedAppIdentifierPrefix'))
PROTOCOL = frozenset(('none','redacted','ApplicationVerificationFailed','PackageInspectionFailed',
    'PackageExtractionFailed','ApplicationAlreadyInstalled','DeviceOSVersionTooLow','DeviceFamilyNotSupported',
    'InstallProhibited','MissingBundleIdentifier','BundleVerificationFailed','InternalError'))
class InstallError(BoundaryError):
    def __init__(self, substage='install-helper', local_class='HelperExit', protocol='none'):
        super().__init__('Standalone installation stopped')
        self.substage=substage if substage in SUBSTAGES else 'install-helper'
        self.local_class=local_class if local_class in CLASSES else 'HelperExit'
        self.protocol=protocol if protocol in PROTOCOL else 'redacted'
        self._mirsa_stage='device-install'
def from_stderr(stderr):
    if not isinstance(stderr,str) or len(stderr)>8192:return InstallError()
    matches=[]
    for line in stderr.splitlines():
        m=re.fullmatch(r'MIRSA_INSTALL_V1 substage=([a-z-]{1,32}) class=([A-Za-z]{1,32}) protocol=([A-Za-z]{1,40})',line)
        if m and m[1] in SUBSTAGES and m[2] in CLASSES and m[3] in PROTOCOL:matches.append(m.groups())
    return InstallError(*matches[0]) if len(matches)==1 else InstallError()
def summary(exc):
    # Type provenance plus repeat membership checks, not arbitrary exception attrs.
    if type(exc) is not InstallError:return None
    if exc.substage not in SUBSTAGES or exc.local_class not in CLASSES or exc.protocol not in PROTOCOL:return None
    stage=exc._mirsa_stage if exc._mirsa_stage in ('device-install','device-connection') else 'device-install'
    return 'stage='+stage+' substage='+exc.substage+' local_class='+exc.local_class+' protocol_error='+exc.protocol
