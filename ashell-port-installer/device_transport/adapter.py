"""One-shot in-process Mirsa update boundary. No auth, reconnect or uninstall.

The caller owns the authenticated Session lifetime and signer-enriched snapshot.
Only the existing Mirsa signer validates provisioning and Mach-O signatures.
"""
import hashlib
import hmac
import os
import plistlib
import re
import secrets
import stat
import time
import tempfile
from contextlib import contextmanager
import zipfile
from dataclasses import dataclass
from types import SimpleNamespace

from .device.services import Afc, ServiceConn, INSTALL
from .snapshot import SnapshotError, catalog_response, compact_snapshot, select_target


class TransportError(Exception):
    def __init__(self, substage, local_class='OperationError', protocol_error='none', reason='none'):
        self.substage, self.local_class = substage, local_class
        self.protocol_error, self.reason = protocol_error, reason
        super().__init__('Mirsa transport stopped (' + substage + ', ' + local_class + ').')


class UnknownOutcome(TransportError):
    """Install may have reached iOS. Never retry this attempt automatically."""
    def __init__(self, substage='install-status'):
        super().__init__(substage, 'UnknownOutcome', reason='install-result-unknown')


@dataclass(frozen=True)
class ProgressEvent:
    phase: str
    done: int = 0
    total: int = 0
    chunk: int = 0
    chunks: int = 0
    percent: object = None
    status: str = ''


@dataclass(frozen=True)
class InstallResult:
    confirmed: bool = True
    outcome: str = 'confirmed'
    cleanup_warning: bool = False
    warnings: tuple = ()
    handoff: str = 'skipped'


_STATUSES = frozenset(('CreatingStagingDirectory', 'ExtractingPackage', 'InspectingPackage',
    'TakingInstallLock', 'PreflightingApplication', 'InstallingEmbeddedProfile',
    'VerifyingApplication', 'CreatingContainer', 'InstallingApplication',
    'PostflightingApplication', 'SandboxingApplication', 'GeneratingApplicationMap',
    'UpdatingApplicationMap', 'CreatingPlaceholder', 'CopyingFiles', 'DownloadingApplication', 'Complete'))
_ERRORS = frozenset(('ApplicationVerificationFailed', 'PackageInspectionFailed',
    'PackageExtractionFailed', 'ApplicationAlreadyInstalled', 'DeviceOSVersionTooLow',
    'DeviceFamilyNotSupported', 'InstallProhibited', 'MissingBundleIdentifier',
    'BundleVerificationFailed', 'InternalError'))


def _freeze(value):
    try:
        data = plistlib.dumps(value, fmt=plistlib.FMT_BINARY, sort_keys=True)
        if len(data) > 65536:
            raise ValueError()
        return data
    except Exception:
        raise TransportError('install-validate', 'LocalValidationError') from None


def _core(value):
    if type(value) is not dict or not all(k in value for k in ('udid', 'apps', 'catalog_complete')):
        raise SnapshotError('invalid-snapshot')
    return {k: value[k] for k in ('udid', 'apps', 'catalog_complete')}


def _close(value):
    if value is not None:
        try:
            value.close()
        except Exception:
            pass


def _emit(callback, event):
    # A terminal/UI failure must not turn a confirmed update into a failed install.
    if callback is not None:
        try:
            callback(event)
        except Exception:
            pass


def _open_ipa(path):
    try:
        before = os.lstat(path)
        if not stat.S_ISREG(before.st_mode) or not 1024 <= before.st_size <= 64 * 1024 * 1024:
            raise ValueError()
        fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
        try:
            after = os.fstat(fd)
            if (before.st_dev, before.st_ino, before.st_size) != (after.st_dev, after.st_ino, after.st_size):
                raise ValueError()
            return os.fdopen(fd, 'rb')
        except BaseException:
            os.close(fd)
            raise
    except Exception:
        raise TransportError('install-validate', 'LocalValidationError') from None


def _digest(file):
    digest = hashlib.sha256()
    for chunk in iter(lambda: file.read(65536), b''):
        digest.update(chunk)
    file.seek(0)
    return digest.hexdigest()


@contextmanager
def _signed_copy(ipa, expected_digest):
    """Own a private, bounded copy so digest, signature and upload agree.

    The signer normalizes paths with Path(), and cannot verify an open fd.
    Never verify the replaceable caller path and then upload another inode.
    Only an already-signed IPA is written, never a pairing/certificate secret.
    """
    with tempfile.TemporaryDirectory(prefix='mirsa-signed-') as directory:
        private = os.path.join(directory, 'Mirsa.ipa')
        with _open_ipa(ipa) as source:
            total = os.fstat(source.fileno()).st_size
            digest = hashlib.sha256()
            descriptor = os.open(private, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(descriptor, 'wb') as dest:
                remaining = total
                while remaining:
                    chunk = source.read(min(65536, remaining))
                    if not chunk:
                        raise TransportError('install-validate', 'ArtifactChanged')
                    digest.update(chunk)
                    dest.write(chunk)
                    remaining -= len(chunk)
                if source.read(1) or not hmac.compare_digest(digest.hexdigest(), expected_digest):
                    raise TransportError('install-validate', 'ArtifactChanged')
        with _open_ipa(private) as held:
            yield private, held


def _verify_artifact(ipa, state):
    """In-process equivalent of signcheck/live/verify_update_artifact.py.

    Parent packages the unchanged baseline mirsa_ashell signer on sys.path.
    No subprocess, account call, private snapshot file or new dependency.
    """
    from mirsa_ashell import update, sign
    plan = update.plan(state)
    update.selected_team(plan, state.get('selected_team'))
    update.require(state.get('target_bundle') == plan['bundle'], 'bundle-mismatch')
    cert = state.get('certificate_der')
    update.require(isinstance(cert, bytes) and 64 < len(cert) <= 16384)
    profiles = {}
    with zipfile.ZipFile(ipa) as archive:
        infos = [x for x in archive.infolist() if x.filename.endswith(('.app/Info.plist', '.appex/Info.plist'))]
        update.require(len(infos) == len(update.SOURCE_COMPONENTS), 'unmappable-artifact-components')
        for info in infos:
            update.require(info.file_size <= 65536)
            bundle = plistlib.loads(archive.read(info))['CFBundleIdentifier']
            update.require(bundle in plan['components'] and bundle not in profiles)
            raw = archive.getinfo(info.filename.rsplit('/', 1)[0] + '/embedded.mobileprovision')
            update.require(raw.file_size <= 4 * 1024 * 1024)
            profile = archive.read(raw)
            sign.validate_profile(profile, cert, plan['udid'], plan['team'], update.profile_bundle(plan, bundle))
            update.requested(plan, bundle, sign.parse_mobileprovision(profile).entitlements)
            profiles[bundle] = profile
    update.require(set(profiles) == set(plan['components']))
    # Baseline raises on any signature mismatch; successful return can be None.
    return sign.verify_signed_ipa(ipa, plan['bundle'], SimpleNamespace(cert_der=cert), profiles, update_plan=plan)


class _UploadReader:
    """Hash exactly the bounded bytes actually uploaded, not a stale path."""
    def __init__(self, file, size):
        self.file, self.remaining = file, size
        self.digest = hashlib.sha256()

    def read(self, count=-1):
        count = self.remaining if count < 0 else min(count, self.remaining)
        chunk = self.file.read(count)
        self.remaining -= len(chunk)
        self.digest.update(chunk)
        return chunk


class DeviceTransport:
    def __init__(self, session, record, on_progress=None):
        self.session, self.record, self.on_progress = session, record, on_progress
        self._issued = set()
        self._binding = None
        self._consumed = False
        self._closed = False
        self._peer = self._peer_identity()
        self._udid = self._device_identity()

    def __enter__(self):
        self._check_open()
        return self

    def __exit__(self, *unused):
        self.close()

    def close(self):
        # Session is caller-owned; only forget this adapter's in-memory authority.
        self._closed = True
        self._binding = None
        self._issued.clear()

    def _check_open(self):
        if self._closed:
            raise TransportError('device-connection', 'ClosedTransport')

    def _peer_identity(self):
        peer = getattr(self.record, 'peer', None)
        return (getattr(peer, 'udid', None), getattr(peer, 'identifier', None), getattr(peer, 'public_key', None))

    def _device_identity(self):
        udid = getattr(self.session, 'udid', None)
        properties = getattr(self.session, 'properties', {})
        actual = properties.get('UniqueDeviceID') if type(properties) is dict else None
        peer = getattr(self.record, 'peer', None)
        expected = getattr(peer, 'udid', None)
        if (type(udid) is not str or re.fullmatch(r'[A-Fa-f0-9-]{20,64}', udid) is None
                or expected != udid or actual not in (None, udid)):
            raise SnapshotError('device-binding')
        return udid

    def _check_device(self):
        self._check_open()
        if self._peer_identity() != self._peer or self._device_identity() != self._udid:
            raise SnapshotError('device-binding')

    def _lookup(self, ids=None):
        service = None
        try:
            service = ServiceConn.open(self.session, INSTALL, timeout=45)
            options = {'ApplicationType': 'User' if ids is None else 'Any'}
            if ids is not None:
                options['BundleIDs'] = list(ids)
            service.send({'Command': 'Lookup', 'ClientOptions': options}, timeout=45)
            reply = service.recv(timeout=45, max_size=16 * 1024 * 1024 if ids is None else 65536)
            if ids is None:
                return catalog_response(reply)
            if (type(reply) is not dict or 'Error' in reply or 'ErrorDescription' in reply
                    or type(reply.get('LookupResult')) is not dict
                    or 'Status' in reply and reply['Status'] != 'Complete'
                    or any(k in reply for k in ('CurrentList', 'CurrentIndex', 'CurrentAmount', 'Total'))):
                raise SnapshotError('lookup-malformed')
            apps = reply['LookupResult']
            if any(k not in ids or type(v) is not dict for k, v in apps.items()):
                raise SnapshotError('lookup-malformed')
            return apps
        except SnapshotError:
            raise
        except TimeoutError:
            raise SnapshotError('lookup-timeout') from None
        except Exception:
            raise SnapshotError('lookup-failed') from None
        finally:
            _close(service)

    def snapshot(self):
        self._check_device()
        result = compact_snapshot(self._lookup(), self._udid)
        if result['apps']:
            _emit(self.on_progress, ProgressEvent('warning', status='identity-policy-relaxed'))
        self._check_device()
        self._issued.add(hashlib.sha256(_freeze(result)).digest())
        return result

    def bind_artifact(self, ipa, snapshot):
        """Bind a signer-enriched snapshot from this adapter to one verified IPA.

        Required signer fields are selected_team, target_bundle, artifact_sha256,
        certificate_der. Returns the same dictionary, without modifying it.
        """
        self._check_device()
        if self._consumed or self._binding is not None:
            raise TransportError('install-validate', 'AttemptConsumed')
        core = _core(snapshot)
        if hashlib.sha256(_freeze(core)).digest() not in self._issued:
            raise SnapshotError('snapshot-binding')
        target = select_target(snapshot, core['apps'])
        expected_digest = snapshot.get('artifact_sha256')
        if (snapshot.get('target_bundle') != target or type(expected_digest) is not str
                or re.fullmatch(r'[0-9a-f]{64}', expected_digest) is None):
            raise TransportError('install-validate', 'LocalValidationError')
        try:
            with _signed_copy(ipa, expected_digest) as (private, file):
                _verify_artifact(private, snapshot)
        except Exception:
            raise TransportError('install-validate', 'LocalValidationError') from None
        self._binding = (_freeze(snapshot), expected_digest, target)
        return snapshot

    def _current(self, expected, target, warnings):
        self._check_device()
        now = compact_snapshot(self._lookup(), self._udid)
        if set(now['apps']) != set(expected['apps']) or select_target(expected, now['apps']) != target:
            raise SnapshotError('target-changed')
        if now['apps'] != expected['apps'] and 'installed-hints-changed' not in warnings:
            warnings.append('installed-hints-changed')
        self._check_device()

    def install(self, ipa, snapshot, on_progress=None):
        self._check_device()
        if self._consumed:
            raise TransportError('install-validate', 'AttemptConsumed')
        self._consumed = True
        if self._binding is None or not hmac.compare_digest(_freeze(snapshot), self._binding[0]):
            raise SnapshotError('artifact-binding')
        _, digest, target = self._binding
        callback = on_progress if on_progress is not None else self.on_progress
        warnings = ['identity-policy-relaxed'] if snapshot['apps'] else []
        self._current(snapshot, target, warnings)
        copy_context = _signed_copy(ipa, digest)
        try:
            private, file = copy_context.__enter__()
        except TransportError:
            raise
        except Exception:
            raise TransportError('install-validate', 'LocalValidationError') from None
        afc = proxy = None
        remote = 'PublicStaging/MirsaSigncheck-' + secrets.token_hex(8) + '.ipa'
        cleanup_warning = False
        attempted_upload = False
        stage = 'install-validate'
        try:
            if not hmac.compare_digest(_digest(file), digest):
                raise TransportError(stage, 'LocalValidationError')
            # Reverify signed authority without ever launching the native helper.
            try:
                _verify_artifact(private, snapshot)
            except Exception:
                raise TransportError(stage, 'LocalValidationError') from None
            stage = 'afc-connect'
            afc = Afc.open(self.session, timeout=45)
            stage = 'afc-staging'
            try:
                afc.mkdir('PublicStaging', timeout=45)
            except Exception as error:
                if getattr(error, 'code', None) != 16:  # AFC ObjectExists only
                    raise
            total = os.fstat(file.fileno()).st_size
            chunks = (total + (1 << 20) - 1) // (1 << 20)
            _emit(callback, ProgressEvent('upload', total=total, chunks=chunks, percent=0))
            last = [0]
            def progress(done, reported_total):
                if (type(done) is not int or type(reported_total) is not int or reported_total != total
                        or not last[0] <= done <= total):
                    raise TransportError('afc-write', 'MalformedProgress')
                last[0] = done
                _emit(callback, ProgressEvent('upload', done, total,
                    (done + (1 << 20) - 1) // (1 << 20), chunks, done * 100 // total))
            stream = _UploadReader(file, total)
            stage = 'afc-write'
            attempted_upload = True
            afc.write_file(remote, stream, total, progress)
            if stream.remaining or file.read(1) or not hmac.compare_digest(stream.digest.hexdigest(), digest) or last[0] != total:
                raise TransportError('afc-write', 'ArtifactChanged')
            # Last read-only check follows upload; target/device changes never install.
            self._current(snapshot, target, warnings)
            stage = 'install-proxy-connect'
            proxy = ServiceConn.open(self.session, INSTALL, timeout=45)
            self._check_device()
            try:
                # Even a partial write here makes outcome unknown, so mark before send.
                proxy.send({'Command': 'Install', 'ClientOptions': {}, 'PackagePath': remote}, timeout=45)
                deadline = time.monotonic() + 300
                complete = False
                for _ in range(1024):
                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        raise TimeoutError()
                    reply = proxy.recv(timeout=min(45, remaining), max_size=65536)
                    if type(reply) is not dict:
                        raise ValueError()
                    if 'Error' in reply or 'ErrorDescription' in reply:
                        symbol = reply.get('Error')
                        safe = symbol if type(symbol) is str and symbol in _ERRORS else 'redacted'
                        raise TransportError('install-status', 'DeviceInstallError', safe)
                    status = reply.get('Status')
                    percent = reply.get('PercentComplete')
                    if (type(status) is not str or not status or len(status) > 128
                            or 'PercentComplete' in reply and (type(percent) is not int or not 0 <= percent <= 100)):
                        raise ValueError()
                    _emit(callback, ProgressEvent('install', percent=percent,
                        status=status if status in _STATUSES else 'Other'))
                    if status == 'Complete':
                        complete = True
                        break
                if not complete:
                    raise ValueError()
            except TransportError:
                raise
            except BaseException:
                raise UnknownOutcome() from None
            # Complete alone is insufficient: require a new, read-only target Lookup.
            try:
                self._check_device()
                found = self._lookup([target])
                self._check_device()
                if set(found) != {target}:
                    raise ValueError()
            except BaseException:
                raise UnknownOutcome('install-confirm') from None
        except (SnapshotError, TransportError):
            raise
        except Exception:
            raise TransportError(stage) from None
        finally:
            try:
                file.close()
                copy_context.__exit__(None, None, None)
            except Exception:
                cleanup_warning = True
            _close(proxy)
            if afc is not None:
                if attempted_upload:
                    try:
                        afc.remove(remote, timeout=45)
                    except Exception:
                        cleanup_warning = True
                _close(afc)
        if cleanup_warning:
            warnings.append('cleanup-failed')
            _emit(callback, ProgressEvent('warning', status='cleanup-failed'))
        return InstallResult(cleanup_warning=cleanup_warning, warnings=tuple(warnings))
