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
IOS_MESSAGES = {
    'ApplicationVerificationFailed':'iOS could not verify the application',
    'PackageInspectionFailed':'iOS could not inspect the installation package',
    'PackageExtractionFailed':'iOS could not extract the installation package',
    'ApplicationAlreadyInstalled':'iOS reports the application is already installed',
    'DeviceOSVersionTooLow':'iOS reports the OS version is too low',
    'DeviceFamilyNotSupported':'iOS reports an unsupported device family',
    'InstallProhibited':'iOS prohibits installation',
    'MissingBundleIdentifier':'iOS reports a missing bundle identifier',
    'BundleVerificationFailed':'iOS could not verify the bundle',
    'InternalError':'iOS reports an internal installation error',
    'redacted':'iOS rejected installation; unrecognized device details were redacted',
}
PREFLIGHT_REASONS = frozenset(('candidate-count','candidate-identity','metadata-dictionary',
    'entitlements-dictionary','team-entitlement','bundle-team-suffix','unsupported-app-id-prefix',
    'application-identifier','bundle-identifier','component-team','get-task-allow','team-metadata',
    'application-groups','keychain-groups','group-containers-dictionary','group-containers-value',
    'plugins-dictionary','plugin-count','extension-role','validation-internal','unknown-namespace','identity-policy-relaxed','duplicate-identity','catalog-incomplete','selected-team','snapshot-size','snapshot-serialization','device-binding','lookup-malformed','lookup-limit','lookup-timeout','lookup-failed'))
PREFLIGHT_COMPONENTS = frozenset(('main','extension','catalog'))
PREFLIGHT_TEAMS = frozenset(('unavailable','invalid','valid','mismatch'))
def _safe_preflight(value):
    return (type(value) is tuple and len(value)==3 and all(type(x) is str for x in value)
            and value[0] in PREFLIGHT_REASONS and value[1] in PREFLIGHT_COMPONENTS
            and value[2] in PREFLIGHT_TEAMS)
class InstallError(BoundaryError):
    def __init__(self, substage='install-helper', local_class='HelperExit', protocol='none'):
        super().__init__('Standalone installation stopped')
        self.substage=substage if substage in SUBSTAGES else 'install-helper'
        self.local_class=local_class if local_class in CLASSES else 'HelperExit'
        self.protocol=protocol if protocol in PROTOCOL else 'redacted'
        self._mirsa_stage='device-install'
        self.preflight=None
        self.warning=False
def from_stderr(stderr):
    if not isinstance(stderr,str) or len(stderr)>8192:return InstallError()
    matches=[]
    for line in stderr.splitlines():
        m=re.fullmatch(r'MIRSA_INSTALL_V1 substage=([a-z-]{1,32}) class=([A-Za-z]{1,32}) protocol=([A-Za-z]{1,40})',line)
        if m and m[1] in SUBSTAGES and m[2] in CLASSES and m[3] in PROTOCOL:matches.append(m.groups())
    error=InstallError(*matches[0]) if len(matches)==1 else InstallError()
    # Optional native detail is accepted only for exactly one recognized preflight
    # failure and exactly one whole fixed-vocabulary line. Never relay raw stderr.
    details=[]
    for line in stderr.splitlines():
        if line.startswith('MIRSA_PREFLIGHT_V1'):
            match=re.fullmatch(r'MIRSA_PREFLIGHT_V1 reason=([a-z-]{1,40}) component=([a-z]{1,16}) team=([a-z]{1,16})',line)
            details.append(match.groups() if match else None)
    if (len(matches)==1 and error.substage=='install-preflight'
            and error.local_class in ('IsolationError','UnsupportedAppIdentifierPrefix')
            and len(details)==1 and _safe_preflight(details[0])):
        error.preflight=details[0]
    warning='MIRSA_PREFLIGHT_WARN_V1 reason=identity-policy-relaxed component=main team=unavailable'
    error.warning=stderr.splitlines().count(warning)==1
    return error
def summary(exc):
    # Type provenance plus repeat membership checks, not arbitrary exception attrs.
    if type(exc) is not InstallError:return None
    if exc.substage not in SUBSTAGES or exc.local_class not in CLASSES or exc.protocol not in PROTOCOL:return None
    stage=exc._mirsa_stage if exc._mirsa_stage in ('device-install','device-connection') else 'device-install'
    result='stage='+stage+' substage='+exc.substage+' local_class='+exc.local_class+' protocol_error='+exc.protocol
    detail=vars(exc).get('preflight')
    if (exc.substage=='install-preflight' and exc.local_class in ('IsolationError','UnsupportedAppIdentifierPrefix')
            and _safe_preflight(detail)):
        result+=' preflight_reason='+detail[0]+' preflight_component='+detail[1]+' preflight_team='+detail[2]
    if exc.local_class=='DeviceInstallError' and exc.protocol in IOS_MESSAGES:
        result+=' ios_message='+IOS_MESSAGES[exc.protocol]
    if vars(exc).get('warning') is True:
        result+=' preflight_warning=identity-policy-relaxed'
    return result
