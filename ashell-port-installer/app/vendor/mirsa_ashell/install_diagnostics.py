"""Versioned fixed native-helper failure grammar, never arbitrary stderr."""
import re
from .errors import BoundaryError
SUBSTAGES = frozenset(('install-connection','install-total','install-validate','install-service',
    'install-proxy-connect','install-proxy-checkin','install-preflight','afc-connect','afc-checkin',
    'afc-staging','afc-read-local','afc-open','afc-write','afc-close','install-request','install-status',
    'install-confirm','afc-cleanup','install-helper','handoff-validate','handoff-connect',
    'handoff-vend','handoff-write','handoff-rename'))
CLASSES = frozenset(('OperationError','TimeoutError','UnexpectedEOF','TransportError',
    'MalformedResponse','ResponseLimit','DeviceInstallError','LocalValidationError','ConnectionError',
    'MissingService','UnsupportedService','IsolationError','IncompleteInstall','HelperExit','UnsupportedAppIdentifierPrefix'))
# Fixed port adapter vocabulary, never exception messages or wire strings.
SUBSTAGES = SUBSTAGES | frozenset(('device-connection',))
CLASSES = CLASSES | frozenset(('UnknownOutcome','ValidationError','ClosedTransport','AttemptConsumed','MalformedProgress','ArtifactChanged'))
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
        self.afc=None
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
    # Newer helpers name the real AFC status for the failed AFC step (fixed names only).
    afc=[d for d in afc_details(stderr) if d[0]==error.substage]
    if len(matches)==1 and len(afc)==1:
        error.afc=afc[0]
    return error
# Fixed AFC status names (idevice AfcError). The code is the numeric AFC status.
AFC_NAMES = frozenset(('Success','UnknownError','OpHeaderInvalid','NoResources','ReadError','WriteError',
    'UnknownPacketType','InvalidArg','ObjectNotFound','ObjectIsDir','PermDenied','ServiceNotConnected',
    'OpTimeout','TooMuchData','EndOfData','OpNotSupported','ObjectExists','ObjectBusy','NoSpaceLeft',
    'OpWouldBlock','IoError','OpInterrupted','OpInProgress','InternalError','MuxError','NoMem',
    'NotEnoughData','DirNotEmpty','UnknownOpcode','InvalidMagic','MissingAttribute','NotAfc','Unlisted'))
# Only our own random staging/handoff names; anything else arrives as "redacted".
_AFC_PATH = r'(PublicStaging/MirsaSigncheck-[0-9a-f]{16}\.ipa|\.mirsa-handoff-[0-9a-f]{16}\.(?:plist|partial)|redacted)'
_AFC_LINE = re.compile(r'MIRSA_AFC_V1 substage=([a-z-]{1,32}) code=(-?[0-9]{1,3}) name=([A-Za-z]{1,24}) path=' + _AFC_PATH)
def afc_details(text):
    """Every whole, fixed-vocabulary MIRSA_AFC_V1 line as (substage, code, name, path)."""
    if not isinstance(text, str) or len(text) > 65536:
        return []
    found = []
    for line in text.splitlines():
        m = _AFC_LINE.fullmatch(line)
        if m and m[1] in SUBSTAGES and m[3] in AFC_NAMES and -1 <= int(m[2]) <= 255:
            found.append((m[1], int(m[2]), m[3], m[4]))
    return found
def _safe_afc(value):
    return (type(value) is tuple and len(value) == 4 and value[0] in SUBSTAGES and type(value[1]) is int
            and -1 <= value[1] <= 255 and value[2] in AFC_NAMES and type(value[3]) is str
            and re.fullmatch(_AFC_PATH, value[3]) is not None)

# Fixed native progress grammar (newer helpers only). Never relayed verbatim.
INSTALL_STATUSES = frozenset(('CreatingStagingDirectory','ExtractingPackage','InspectingPackage',
    'TakingInstallLock','PreflightingApplication','InstallingEmbeddedProfile','VerifyingApplication',
    'CreatingContainer','InstallingApplication','PostflightingApplication','SandboxingApplication',
    'GeneratingApplicationMap','UpdatingApplicationMap','CreatingPlaceholder','CopyingFiles',
    'DownloadingApplication','Complete','Other'))
_UPLOAD = re.compile(r'MIRSA_PROGRESS_V1 phase=upload percent=([0-9]{1,3}) chunk=([0-9]{1,6})/([0-9]{1,6}) bytes=([0-9]{1,10})/([0-9]{1,10})')
_INSTALL = re.compile(r'MIRSA_PROGRESS_V1 phase=install(?: percent=([0-9]{1,3}))? status=([A-Za-z]{1,40})')
def progress_event(line):
    """Parse one native progress line into a fixed tuple, or None."""
    if not isinstance(line, str) or len(line) > 200:
        return None
    m = _UPLOAD.fullmatch(line)
    if m:
        pct, chunk, chunks, done, total = (int(x) for x in m.groups())
        if pct <= 100 and chunk <= chunks and done <= total:
            return ('upload', pct, chunk, chunks, done, total)
        return None
    m = _INSTALL.fullmatch(line)
    if m and m[2] in INSTALL_STATUSES:
        pct = None if m[1] is None else int(m[1])
        if pct is None or pct <= 100:
            return ('install', pct, m[2])
    return None

HANDOFF_RESULTS = {'MIRSA_HANDOFF_V1 result=ok': 'ok'}
_HANDOFF_FAIL = re.compile(r'MIRSA_HANDOFF_V1 result=failed substage=([a-z-]{1,32}) class=([A-Za-z]{1,32})')
def handoff_result(text):
    """('ok',) / ('failed', substage, class) / None from exactly one fixed handoff line."""
    if not isinstance(text, str) or len(text) > 65536:
        return None
    found = []
    for line in text.splitlines():
        if line in HANDOFF_RESULTS:
            found.append(('ok',))
        else:
            m = _HANDOFF_FAIL.fullmatch(line)
            if m and m[1] in SUBSTAGES and m[2] in CLASSES:
                found.append(('failed', m[1], m[2]))
    return found[0] if len(found) == 1 else None

# Exact native success lines, printed only after install-confirm found the app.
CONFIRMED_LINES = {
    'update': 'Mirsa installation completed and identity was found. Device launch is not tested.',
    'standalone': 'تم تأكيد تثبيت Mirsa Signcheck Test. مرسى ما تغيّر.',
}
_WARN = re.compile(r'MIRSA_INSTALL_WARN_V1 substage=afc-cleanup class=([A-Za-z]{1,32}) reason=(already-removed|cleanup-failed)')
CLEANUP_REASONS = frozenset(('already-removed', 'cleanup-failed', 'after-confirm'))

def cleanup_warning(returncode, stdout, stderr, mode):
    """Return a fixed cleanup-warning reason when the install itself was confirmed.

    Newer helpers exit 0 and print MIRSA_INSTALL_WARN_V1. The shipped helper exits 1
    with substage=afc-cleanup, but only after install-confirm succeeded and printed
    its fixed confirmation line (installd removes PublicStaging itself), so that
    exact combination is a successful install with a staging-cleanup warning.
    """
    if mode not in CONFIRMED_LINES or not isinstance(stdout, str) or not isinstance(stderr, str):
        return None
    if len(stdout) > 65536 or len(stderr) > 8192:
        return None
    confirmed = stdout.splitlines().count(CONFIRMED_LINES[mode]) == 1
    if returncode == 0:
        warns = [m for m in map(_WARN.fullmatch, stderr.splitlines()) if m and m[1] in CLASSES]
        return warns[0][2] if confirmed and len(warns) == 1 else None
    if not confirmed:
        return None
    error = from_stderr(stderr)
    if error.substage != 'afc-cleanup' or error.local_class not in ('OperationError', 'TimeoutError'):
        return None
    detail = [d for d in afc_details(stderr) if d[0] == 'afc-cleanup']
    if len(detail) == 1 and detail[0][2] == 'ObjectNotFound':
        return 'already-removed'
    return 'after-confirm'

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
    afc=vars(exc).get('afc')
    if _safe_afc(afc) and afc[0]==exc.substage:
        result+=' afc_code='+str(afc[1])+' afc_name='+afc[2]+' afc_path='+afc[3]
    elif exc.substage.startswith(('afc-','handoff-')) and exc.local_class=='OperationError':
        # The shipped helper discards the AFC status; say so instead of guessing.
        result+=' afc_code=unreported'
    return result
