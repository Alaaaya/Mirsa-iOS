"""IPA signing orchestration (port of personal_sign.rs + personal_nested.rs
+ bundle.rs Bundle::sign_inner).

Pipeline: extract -> refuse encrypted -> inventory -> id_map (team-suffix)
-> rewrite bundle IDs -> constrain entitlements per profile -> sign
deepest-first (sub-bundles, loose dylibs, CodeResources, executable) ->
re-pack -> self-verify. The signed IPA lives inside the caller's
transient_workspace dir.
"""
import hashlib
import os
import plistlib
import shutil
import struct
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path

from cryptography import x509
from cryptography.hazmat.primitives import serialization

from . import archive, codesign, coderesources
from .cms import build_apple_cms, build_cert_chain, bundled_apple_chain_candidates, verify_cms
from .errors import BoundaryError, signing_refusal, signing_reason_scope
from .net import diagnostic_substage, signing_bundle
from .mobileprovision import parse_mobileprovision, verify_mobileprovision

APP_GROUPS = "com.apple.security.application-groups"
ENTRY_LIMIT = 30000


# ---------------------------------------------------------------------------
# Signing progress (diagnostics only; no signals, timers or threads)
# ---------------------------------------------------------------------------

class SigningProgress:
    """Fixed English progress lines with elapsed seconds since local signing began.

    say() always prints; tick() prints at most once per THROTTLE seconds and is
    meant for per-file loops. Only time.monotonic() is polled, inline.
    """
    THROTTLE = 5.0

    def __init__(self, sink=None, clock=time.monotonic):
        self.sink = sink
        self.clock = clock
        self.started = clock()
        self.last = None

    def elapsed(self):
        return int(self.clock() - self.started)

    def say(self, text):
        self.last = self.clock()
        if self.sink is not None:
            self.sink("Signing: %s (%ds elapsed)." % (text, int(self.last - self.started)))

    def tick(self, text):
        now = self.clock()
        if self.last is None or now - self.last >= self.THROTTLE:
            self.say(text)


def as_signing_progress(progress):
    if isinstance(progress, SigningProgress):
        return progress
    return SigningProgress(progress if callable(progress) else None)


def _bundle_role(path, is_root):
    if is_root:
        return "main"
    suffix = Path(path).suffix
    return {".appex": "extension", ".framework": "framework"}.get(suffix, "bundle")


# ---------------------------------------------------------------------------
# Identity helpers (personal_nested.rs / personal_sign.rs)
# ---------------------------------------------------------------------------

def matches_id(pattern, ident):
    if pattern.endswith("*"):
        prefix = pattern[:-1]
        return "*" not in prefix and ident.startswith(prefix)
    return pattern == ident


def valid_id(ident):
    if not ident or len(ident) > 255:
        return False
    return all(part and all(c.isalnum() or c == "-" for c in part)
               for part in ident.split("."))


class Node:
    def __init__(self, path, ident, framework, info):
        self.path = Path(path)
        self.id = ident
        self.framework = framework
        self.info = info

    def executable(self):
        name = self.info.get("CFBundleExecutable")
        if not isinstance(name, str) or not name or "/" in name or "\\" in name \
                or ":" in name or name in (".", ".."):
            raise BoundaryError("Unsafe bundle executable name")
        return self.path / name


def _walk(root, out, depth=0):
    if depth > 64:
        raise BoundaryError("Directory tree is too deep")
    for entry in sorted(os.scandir(root), key=lambda e: e.name):
        path = Path(entry.path)
        if entry.is_symlink() or (not entry.is_dir() and not entry.is_file()):
            raise BoundaryError("Links and special files are unsupported")
        if len(out) >= ENTRY_LIMIT:
            raise BoundaryError("Too many files")
        out.append(path)
        if entry.is_dir():
            _walk(path, out, depth + 1)


def inventory(root):
    """All .app/.appex/.framework dirs with Info.plist, root first."""
    root = Path(root)
    files = []
    _walk(root, files)
    paths = [root] + [p for p in files
                      if p.is_dir() and p.suffix in (".app", ".appex", ".framework")]
    nodes = []
    seen = set()
    for path in paths:
        info_path = path / "Info.plist"
        if not info_path.exists():
            if path == root:
                raise BoundaryError("Missing Info.plist at app root")
            continue
        info = plistlib.loads(info_path.read_bytes())
        if not isinstance(info, dict):
            raise BoundaryError("Info.plist is not a dictionary")
        ident = info.get("CFBundleIdentifier")
        if not isinstance(ident, str) or not ident:
            raise BoundaryError("Missing bundle identifier")
        if not valid_id(ident) or ident in seen:
            raise BoundaryError("Invalid or duplicate bundle identifier")
        seen.add(ident)
        framework = path.suffix == ".framework"
        node = Node(path, ident, framework, info)
        node.executable()
        nodes.append(node)
        if len(nodes) > 256:
            raise BoundaryError("Too many nested bundles")
    return nodes


def id_map(nodes, old, new):
    mapping = {}
    seen = set()
    for node in nodes:
        if node.framework or old == new:
            mapped = node.id
        elif node.id == old:
            mapped = new
        elif node.id.startswith(old + "."):
            mapped = new + "." + node.id[len(old) + 1:]
        else:
            raise BoundaryError(
                "Extension %s is not under the main app id; use a profile "
                "with the original app id" % node.id)
        if not valid_id(mapped) or mapped in seen:
            raise BoundaryError("Bundle id conflict after mapping")
        seen.add(mapped)
        mapping[node.id] = mapped
    return mapping


def select_profile(patterns, ident):
    """Most specific profile pattern covering ident, or None."""
    candidates = []
    for i, pattern in enumerate(patterns):
        if "." not in pattern:
            continue
        prefix, scope = pattern.split(".", 1)
        if not valid_id(prefix):
            continue
        if scope.endswith("*"):
            scope_base = scope[:-1]
            valid = (not scope_base or (scope_base.endswith(".")
                                         and valid_id(scope_base[:-1])))
        else:
            valid = valid_id(scope)
        if not valid or scope.count("*") > 1:
            continue
        if matches_id(pattern, "%s.%s" % (prefix, ident)):
            candidates.append((("*" not in scope), len(scope), -i, i))
    if not candidates:
        return None
    candidates.sort()
    return candidates[-1][3]


def _rewrite_refs(value, mapping):
    if isinstance(value, dict):
        for key, item in value.items():
            if key in ("CFBundleIdentifier", "WKCompanionAppBundleIdentifier",
                       "WKAppBundleIdentifier",
                       "NSExtensionContainingAppBundleIdentifier"):
                if isinstance(item, str) and item in mapping:
                    value[key] = mapping[item]
            elif key == "BGTaskSchedulerPermittedIdentifiers" and isinstance(item,list):
                for i,ident in enumerate(item):
                    if isinstance(ident,str):
                        for old,new in sorted(mapping.items(),key=lambda p:-len(p[0])):
                            if ident==old or ident.startswith(old+"."):
                                item[i]=new+ident[len(old):];break
            else:
                _rewrite_refs(item, mapping)
    elif isinstance(value, list):
        for item in value:
            _rewrite_refs(item, mapping)


def rewrite_node(node, mapping):
    _rewrite_refs(node.info, mapping)
    (node.path / "Info.plist").write_bytes(
        plistlib.dumps(node.info, fmt=plistlib.FMT_BINARY))
    profile_path = node.path / "embedded.mobileprovision"
    if node.framework and profile_path.exists():
        profile_path.unlink()


# ---------------------------------------------------------------------------
# Entitlement constraining (personal_nested.rs)
# ---------------------------------------------------------------------------

def _authorized(request, allowed):
    if isinstance(request, str) and isinstance(allowed, str):
        return matches_id(allowed, request)
    if isinstance(request, list) and isinstance(allowed, list):
        return all(any(_authorized(r, a) for a in allowed) for r in request)
    if isinstance(request, dict) and isinstance(allowed, dict):
        return all(k in allowed and _authorized(v, allowed[k])
                   for k, v in request.items())
    return type(request) is type(allowed) and request == allowed


def _intersection(request, allowed):
    if isinstance(request, list) and isinstance(allowed, list):
        kept = [r for r in request
                if any(_authorized(r, a) for a in allowed)]
        if not kept and request:
            return None
        return kept
    if isinstance(request, dict) and isinstance(allowed, dict):
        kept = {}
        for k, r in request.items():
            if k in allowed:
                v = _intersection(r, allowed[k])
                if v is not None:
                    kept[k] = v
        if not kept and request:
            return None
        return kept
    if _authorized(request, allowed):
        return request
    return None


def _concrete_group(s):
    return (isinstance(s, str) and s.startswith("group.")
            and valid_id(s) and len(s) > len("group."))


def _group_authorized(s, allowed):
    groups = allowed.get(APP_GROUPS)
    return (_concrete_group(s) and isinstance(groups, list)
            and any(isinstance(p, str) and matches_id(p, s) for p in groups))


def prepare_app_groups(request, allowed):
    """Seed ONLY concrete groups explicitly granted by this profile when
    the app requests none. Never invent a group id."""
    if APP_GROUPS in request:
        return
    groups = allowed.get(APP_GROUPS)
    if not isinstance(groups, list):
        return
    concrete = [g for g in groups if _concrete_group(g)]
    if concrete:
        request[APP_GROUPS] = list(concrete)


def app_group_plan(pairs):
    """One concrete group per original, authorized by EVERY profile whose
    app requests it. None means disjoint capabilities: never split storage."""
    consumers = {}
    for request, allowed in pairs:
        groups = request.get(APP_GROUPS)
        if not isinstance(groups, list):
            continue
        for group in groups:
            if _concrete_group(group):
                consumers.setdefault(group, []).append(allowed)
    plan = {}
    used = set()
    for original, profiles in consumers.items():
        if all(_group_authorized(original, a) for a in profiles):
            used.add(original)
            plan[original] = original
    for original, profiles in consumers.items():
        if original in plan:
            continue
        candidates = set()
        for profile in profiles:
            groups = profile.get(APP_GROUPS)
            if not isinstance(groups, list):
                continue
            for pattern in groups:
                if not isinstance(pattern, str):
                    continue
                if _concrete_group(pattern):
                    candidates.add(pattern)
                if pattern.endswith(".*"):
                    scope = pattern[:-2]
                    if scope.startswith("group.") and valid_id(scope):
                        candidates.add("%s.%s" % (scope, original[len("group."):]))
        mapped = None
        for candidate in sorted(candidates):
            if candidate not in used and all(
                    _group_authorized(candidate, a) for a in profiles):
                mapped = candidate
                break
        if mapped is not None:
            used.add(mapped)
        plan[original] = mapped
    return plan


def constrain_with_groups(request, allowed, prefix, ident, team, mapping,
                          groups, strict=False):
    """Intersect requested entitlements with the profile's. Non-strict
    (default): drop unauthorized keys with a warning. Strict: error.
    Returns (entitlements, dropped_keys)."""
    out = {}
    dropped = []
    for key, value in request.items():
        if key in ("application-identifier", "com.apple.developer.team-identifier"):
            continue
        v = value
        if key == "keychain-access-groups" and isinstance(v, list):
            rebased = []
            for group in v:
                if isinstance(group, str) and "." in group:
                    _, old = group.split(".", 1)
                    rebased.append("%s.%s" % (prefix, mapping.get(old, old)))
                else:
                    rebased.append(group)
            v = rebased
        if key == APP_GROUPS and not strict and isinstance(v, list):
            mapped = []
            for original in v:
                if not isinstance(original, str):
                    continue
                replacement = groups.get(original)
                if replacement is not None and _group_authorized(replacement, allowed) \
                        and replacement not in mapped:
                    mapped.append(replacement)
            v = mapped
        filtered = None
        if key in allowed:
            filtered = _intersection(v, allowed[key])
        if key == APP_GROUPS and isinstance(filtered, list) and not filtered:
            filtered = None
        changed_groups = key == APP_GROUPS and v != request.get(key)
        if changed_groups or filtered != v:
            if strict:
                raise BoundaryError(
                    "Required entitlement %s is not in the profile" % key)
            dropped.append(key)
        if filtered is not None:
            out[key] = filtered
    out["get-task-allow"] = allowed.get("get-task-allow") is True
    out["application-identifier"] = "%s.%s" % (prefix, ident)
    out["com.apple.developer.team-identifier"] = team
    if ident == "com.alaa.mirsa.setup":
        # Setup receiver secrets default to its app-private keychain group.
        # Preserve other authorized existing groups AFTER it. Full Mirsa unchanged.
        private_group = "%s.%s" % (prefix, ident)
        if not _intersection([private_group], allowed.get("keychain-access-groups", [])):
            raise BoundaryError("Setup private keychain group not authorized")
        existing = out.get("keychain-access-groups", [])
        out["keychain-access-groups"] = [private_group] + [g for g in existing if g != private_group]
    return out, dropped


def constrain(request, allowed, prefix, ident, team, mapping, strict=False):
    groups = app_group_plan([(request, allowed)])
    return constrain_with_groups(request, allowed, prefix, ident, team,
                                 mapping, groups, strict=strict)


# ---------------------------------------------------------------------------
# Identity / profile validation
# ---------------------------------------------------------------------------

def validate_key_certificate(key_der, cert_der):
    """The RSA private key must match the certificate's public key."""
    key = serialization.load_der_private_key(key_der, password=None)
    cert = x509.load_der_x509_certificate(cert_der)
    public = cert.public_key()
    key_public = key.public_key()
    if public.public_numbers() != key_public.public_numbers():
        raise signing_refusal("Private key does not match the certificate", "key-cert-mismatch")


def setup_profile_prefix(parsed):
    prefixes=parsed.plist.get("ApplicationIdentifierPrefix")
    if (not isinstance(prefixes,list) or len(prefixes)!=1 or
        not isinstance(prefixes[0],str) or len(prefixes[0])!=10 or
        any(c not in "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" for c in prefixes[0]) or
        parsed.entitlements.get("application-identifier")!=prefixes[0]+".com.alaa.mirsa.setup"):
        raise BoundaryError("Setup profile application prefix invalid")
    return prefixes[0]


def setup_existing_groups(parsed, groups):
    prefix=setup_profile_prefix(parsed)
    allowed=parsed.entitlements
    if (not isinstance(groups,list) or not groups or len(groups)>32 or
        len(set(g for g in groups if isinstance(g,str)))!=len(groups) or
        any(not isinstance(g,str) or not g.startswith(prefix+".") for g in groups) or
        _intersection(groups,allowed.get("keychain-access-groups",[]))!=groups):
        raise BoundaryError("Existing Setup keychain groups not authorized")
    return list(groups)


def validate_profile(profile_bytes, cert_der, udid, team_id, bundle_id,
                     expected_groups=None):
    """Expiry, UDID, certificate-in-profile and team checks (Part 3 rules)."""
    with signing_reason_scope("profile-invalid"):
        parsed = parse_mobileprovision(profile_bytes)
    # A legacy AppIdentifierPrefix is not a TeamIdentifier mismatch.
    # Fail clearly rather than attempting an unproved data/keychain migration.
    appid=parsed.entitlements.get("application-identifier")
    suffix="."+bundle_id
    if bundle_id!="com.alaa.mirsa.setup" and type(appid) is str and appid.endswith(suffix):
        prefix=appid[:-len(suffix)]
        if prefix!=team_id and parsed.team_identifier==team_id and parsed.entitlements.get("com.apple.developer.team-identifier")==team_id:
            from . import update
            update.require(not update.valid_team(prefix),'unsupported-app-id-prefix')
    with signing_reason_scope("profile-invalid"):
        extra=({"application_prefix":setup_profile_prefix(parsed)} if bundle_id=="com.alaa.mirsa.setup" else {})
        verify_mobileprovision(parsed, team_id=team_id, udid=udid,
                               bundle_id=bundle_id,
                               expected_app_groups=expected_groups or (),
                               our_cert_der=cert_der, **extra)
    return parsed


# ---------------------------------------------------------------------------
# Bundle signing (bundle.rs Bundle::sign_inner)
# ---------------------------------------------------------------------------

class BundleSigningSettings:
    def __init__(self, team_id, main_entitlements, cms_signer,
                 entitlements_by_bundle_id=None,
                 embedded_mobileprovisions_by_bundle_id=None,
                 omit_embedded_mobileprovision=False,
                 cms_blob_reservation=codesign.DEFAULT_CMS_BLOB_RESERVATION):
        self.team_id = team_id
        self.main_entitlements = main_entitlements
        self.cms_signer = cms_signer
        self.entitlements_by_bundle_id = entitlements_by_bundle_id or {}
        self.embedded_mobileprovisions_by_bundle_id = (
            embedded_mobileprovisions_by_bundle_id or {})
        self.omit_embedded_mobileprovision = omit_embedded_mobileprovision
        self.cms_blob_reservation = cms_blob_reservation
        # Diagnostics only: progress lines and bundle position for error summaries.
        self.progress = SigningProgress()
        self.order = {}


def _sub_bundles(bundle_path):
    bundles = []
    for folder in ("Frameworks", "PlugIns"):
        folder_path = bundle_path / folder
        if not folder_path.is_dir():
            continue
        for entry in sorted(folder_path.iterdir(), key=lambda p: p.name):
            if entry.is_dir() and (entry / "Info.plist").exists():
                bundles.append(entry)
    return bundles


def sign_bundle(bundle_path, settings, is_root=True):
    """Sign one bundle; returns its CodeResourcesMaps."""
    bundle_path = Path(bundle_path)
    order = getattr(settings, "order", None) or {}
    index, total = order.get(str(bundle_path), (None, len(order)))
    role = _bundle_role(bundle_path, is_root)
    if index is None:
        return _sign_bundle(bundle_path, settings, is_root, None, role)
    with signing_bundle(index, total, role):
        return _sign_bundle(bundle_path, settings, is_root, (index, total), role)


def _sign_bundle(bundle_path, settings, is_root, position, role):
    steps = getattr(settings, "progress", None) or SigningProgress()
    with diagnostic_substage("signing-bundle"):
        fairplay = bundle_path / coderesources.FAIRPLAY_DIR
        if fairplay.exists():
            shutil.rmtree(fairplay)
        info = plistlib.loads((bundle_path / "Info.plist").read_bytes())
        bundle_id = info.get("CFBundleIdentifier")
        executable = info.get("CFBundleExecutable")
        if not isinstance(bundle_id, str) or not isinstance(executable, str):
            raise BoundaryError("Bundle is missing identifier or executable")
        sub_bundles = _sub_bundles(bundle_path)

        sig_dir = bundle_path / coderesources.CODE_SIGNATURE_DIR
        sig_dir.mkdir(parents=True, exist_ok=True)
        code_resources_path = sig_dir / coderesources.CODE_RESOURCES_FILE
        if code_resources_path.exists():
            code_resources_path.unlink()

        info_data = plistlib.dumps(info, fmt=plistlib.FMT_BINARY)
        (bundle_path / "Info.plist").write_bytes(info_data)

        profile_path = bundle_path / "embedded.mobileprovision"
        mobileprovision = settings.embedded_mobileprovisions_by_bundle_id.get(bundle_id)
        if mobileprovision is None and is_root:
            mobileprovision = settings.embedded_mobileprovisions_by_bundle_id.get(None)
        if settings.omit_embedded_mobileprovision:
            if profile_path.is_symlink() or profile_path.is_file():
                profile_path.unlink()
            elif profile_path.exists():
                raise BoundaryError("embedded.mobileprovision is a directory")
        elif mobileprovision is not None:
            profile_path.write_bytes(mobileprovision)

    # Sub-bundles first (deepest-first), then own files.
    sub_results = []
    for sub in sub_bundles:
        sub_maps = sign_bundle(sub, settings, is_root=False)
        with diagnostic_substage("signing-bundle"):
            sub_info = plistlib.loads((sub / "Info.plist").read_bytes())
        sub_results.append({
            "path": sub,
            "relative_root": os.path.relpath(sub, bundle_path).replace(os.sep, "/"),
            "executable": sub_info.get("CFBundleExecutable"),
            "resources": sub_maps,
        })

    label = ("bundle %d/%d (%s)" % (position[0], position[1], role)) if position else "bundle (%s)" % role
    steps.say("signing " + label)
    with diagnostic_substage("signing-bundle"):
        resource_files, libraries = coderesources.collect_bundle_files(
            bundle_path, executable, sub_bundles)
    with diagnostic_substage("signing-dylib"):
        for number, lib in enumerate(libraries, 1):
            steps.tick("%s, loose library %d/%d" % (label, number, len(libraries)))
            lib=Path(lib)
            config = codesign.MachOConfig(
                lib.name, settings.team_id, {},
                cms_signer=settings.cms_signer,
                cms_blob_reservation=settings.cms_blob_reservation)
            codesign.sign_macho_file(lib, config)

    steps.say("CodeResources for " + label)
    with diagnostic_substage("signing-coderesources"):
        maps = coderesources.CodeResourcesMaps()
        for sub in sub_results:
            maps.merge_rerooted(sub["relative_root"], sub["resources"])
            maps.insert_hash(coderesources.hash_bundle_file(
                bundle_path, sub["path"] / sub["executable"]))
            maps.insert_hash(coderesources.hash_bundle_file(
                bundle_path, sub["path"] / coderesources.CODE_SIGNATURE_DIR
                / coderesources.CODE_RESOURCES_FILE))
        for number, path in enumerate(resource_files, 1):
            steps.tick("CodeResources for %s, file %d/%d" % (label, number, len(resource_files)))
            maps.insert_hash(coderesources.hash_bundle_file(bundle_path, path))

        code_resources = coderesources.encode_code_resources(maps)
        code_resources_path.write_bytes(code_resources)

    steps.say("code signature for " + label)
    with diagnostic_substage("signing-codedirectory"):
        entitlements = settings.entitlements_by_bundle_id.get(bundle_id)
        if entitlements is None:
            entitlements = settings.main_entitlements if is_root else {}
        config = codesign.MachOConfig(
            bundle_id, settings.team_id, entitlements,
            cms_signer=settings.cms_signer,
            info_plist=info_data, code_resources=code_resources,
            cms_blob_reservation=settings.cms_blob_reservation)
        # CMS failures inside are labelled signing-cms by the signer wrapper.
        codesign.sign_macho_file(bundle_path / executable, config)
    return maps


# ---------------------------------------------------------------------------
# Full IPA pipeline
# ---------------------------------------------------------------------------

class SigningIdentity:
    def __init__(self, key_der, cert_der, chain_der=()):
        self.key_der = key_der
        self.cert_der = cert_der
        self.chain_der = tuple(chain_der)


def sign_ipa(ipa_path, identity, profiles, team_id, udid, work_dir,
             progress=None, update_plan=None, setup_identity=False, setup_keychain_groups=None):
    """Sign an IPA with a free Apple ID identity.

    profiles: dict[mapped_bundle_id, profile_bytes] — one per non-framework
    bundle, including the LiveActivity appex. The app's bundle IDs are
    rewritten to their team-suffixed forms (<bundle>.<teamId>) before
    signing, matching the App IDs Part 3 registered.
    Returns the signed IPA path inside work_dir.
    """
    ipa_path = Path(ipa_path)
    work_dir = Path(work_dir)
    steps = as_signing_progress(progress)
    steps.say("checking signing key and certificate")
    with diagnostic_substage("signing-validate-key"):
        validate_key_certificate(identity.key_der, identity.cert_der)
        cert = x509.load_der_x509_certificate(identity.cert_der)
        now = datetime.now(timezone.utc)
        # cryptography 3.4.8 (a-Shell) has no not_valid_after_utc (added in 42.0);
        # not_valid_after is a naive UTC datetime there.
        not_after = getattr(cert, "not_valid_after_utc", None)
        if not_after is None:
            not_after = cert.not_valid_after.replace(tzinfo=timezone.utc)
        if not_after <= now:
            raise signing_refusal("Signing certificate has expired", "certificate-expired")

    steps.say("extracting IPA")
    with diagnostic_substage("signing-extract"), signing_reason_scope("zip"):
        extract_dir = work_dir / "extracted"
        extract_dir.mkdir(parents=True, exist_ok=True)
        # The main bundle id comes from the IPA itself; source.download() has
        # already verified it against the catalog via inspect_ipa().
        import zipfile as _zipfile
        with _zipfile.ZipFile(ipa_path) as z:
            main_info_name = next(
                n for n in z.namelist()
                if len(n.split("/")) == 3 and n.startswith("Payload/")
                and n.endswith(".app/Info.plist"))
            main_info = plistlib.loads(z.read(main_info_name))
        old_main_id = main_info.get("CFBundleIdentifier")
        if not isinstance(old_main_id, str):
            raise BoundaryError("Main app has no bundle identifier")
        archive.extract_ipa(ipa_path, extract_dir, expected_bundle=old_main_id,
                            tick=lambda i, n: steps.tick("extracting IPA, file %d/%d" % (i, n)))
        app_root = next(extract_dir.glob("Payload/*.app"))
        info = plistlib.loads((app_root / "Info.plist").read_bytes())
        if info.get("CFBundleIdentifier") != old_main_id:
            raise BoundaryError("Extracted app identity differs from IPA")
    with diagnostic_substage("signing-inventory"):
        if update_plan is not None:
            from . import update
            update.selected_team(update_plan,team_id)
            update.require(old_main_id==update.SOURCE)
            new_main_id=update_plan['bundle']
        elif setup_identity:
            if old_main_id != "com.alaa.mirsa.setup":
                raise BoundaryError("Setup signing requires exact Setup bundle")
            new_main_id = old_main_id
        else:
            new_main_id = "%s.%s" % (old_main_id, team_id)

        nodes = inventory(app_root)
        if setup_identity and (len(nodes) != 1 or nodes[0].framework):
            raise BoundaryError("Setup signing requires one standalone bundle")
        mapping = (update.mapping(update_plan, [n.id for n in nodes])
                   if update_plan is not None else id_map(nodes, old_main_id, new_main_id))

    # Refuse encrypted binaries before touching anything.
    steps.say("checking %d bundle executables" % len(nodes))
    with diagnostic_substage("signing-encryption-check"):
        for node in nodes:
            exe = node.executable()
            if codesign.is_encrypted_macho(exe.read_bytes()):
                raise signing_refusal(
                    "Encrypted binary %s cannot be signed; decrypt first" % exe.name,
                    "encrypted-binary")

    # Rewrite bundle IDs.
    with diagnostic_substage("signing-rewrite-ids"):
        for node in nodes:
            rewrite_node(node, mapping)

    # Profiles + entitlements per node.
    steps.say("checking provisioning profiles")
    parsed_profiles = {}
    entitlements_by_bundle = {}
    pairs = []
    with diagnostic_substage("signing-profiles"):
        for node in nodes:
            mapped_id = mapping[node.id]
            if node.framework:
                continue
            profile_bytes = profiles.get(mapped_id)
            if profile_bytes is None:
                raise signing_refusal(
                    "No profile for bundle %s; run Part 3 provisioning first" % mapped_id,
                    "profile-missing")
            profile_id = mapped_id
            if update_plan is not None:
                profile_id = update.profile_bundle(update_plan, mapped_id)
                if profile_id != mapped_id:
                    update.require(profile_bytes == profiles.get(profile_id))
            parsed = validate_profile(profile_bytes, identity.cert_der, udid,
                                      team_id, profile_id)
            parsed_profiles[mapped_id] = parsed
            requested = codesign.read_entitlements(node.executable().read_bytes())
            allowed = parsed.plist.get("Entitlements", {})
            if setup_identity and setup_keychain_groups is not None:
                requested["keychain-access-groups"]=setup_existing_groups(parsed,setup_keychain_groups)
            if not isinstance(allowed, dict):
                allowed = {}
            if update_plan is not None:
                requested=update.requested(update_plan,mapped_id,allowed)
            if update_plan is None:
                prepare_app_groups(requested, allowed)
            pairs.append((requested, allowed))
    warnings = []
    with diagnostic_substage("signing-entitlements"):
        groups_plan = app_group_plan(pairs)
        for node in nodes:
            if node.framework:
                continue
            mapped_id = mapping[node.id]
            parsed = parsed_profiles[mapped_id]
            requested = codesign.read_entitlements(node.executable().read_bytes())
            allowed = parsed.plist.get("Entitlements", {})
            if setup_identity and setup_keychain_groups is not None:
                requested["keychain-access-groups"]=setup_existing_groups(parsed,setup_keychain_groups)
            if update_plan is not None:
                requested=update.requested(update_plan,mapped_id,allowed)
            if update_plan is not None:
                # requested() validates coherent selected-account entitlements against the
                # selected profile. Setup ReuseMain deliberately retains the main
                # application identifier and keychains on its extension.
                entitlements, dropped = dict(requested), []
            else:
                prepare_app_groups(requested, allowed)
                entitlements, dropped = constrain_with_groups(
                    requested, allowed, setup_profile_prefix(parsed) if setup_identity else team_id, mapped_id, team_id, mapping,
                    groups_plan)
            if dropped:
                warnings.append({"bundle": mapped_id, "dropped_entitlements": dropped})
            entitlements_by_bundle[mapped_id] = entitlements

    # Certificate chain: profile certs + bundled Apple intermediates.
    with diagnostic_substage("signing-chain"):
        candidates = list(bundled_apple_chain_candidates())
        for parsed in parsed_profiles.values():
            candidates.extend(parsed.developer_certificates)
        chain = build_cert_chain(identity.cert_der, candidates)

    def cms_signer(code_directories):
        with diagnostic_substage("signing-cms"):
            return build_apple_cms(code_directories, identity.key_der,
                                   identity.cert_der, chain,
                                   signing_time=datetime.now(timezone.utc))

    settings = BundleSigningSettings(
        team_id, entitlements_by_bundle.get(new_main_id, {}), cms_signer,
        entitlements_by_bundle_id=entitlements_by_bundle,
        embedded_mobileprovisions_by_bundle_id={
            mapped_id: profiles[mapped_id]
            for mapped_id in parsed_profiles},
        cms_blob_reservation=codesign.DEFAULT_CMS_BLOB_RESERVATION)
    settings.progress = steps
    # Bundle numbers follow inventory order (main app is 1), same as verification.
    settings.order = {str(node.path): (number, len(nodes)) for number, node in enumerate(nodes, 1)}
    sign_bundle(app_root, settings, is_root=True)

    steps.say("writing signed IPA")
    signed_ipa = work_dir / "Mirsa-private.ipa"
    with diagnostic_substage("signing-zip"), signing_reason_scope("zip"):
        archive.repack_ipa(extract_dir, signed_ipa,
                           tick=lambda i, n: steps.tick("writing signed IPA, entry %d/%d" % (i, n)))
    steps.say("verifying signed IPA")
    with diagnostic_substage("signing-verify-inner"):
        report = verify_signed_ipa(signed_ipa, new_main_id, identity, profiles,
                                   update_plan=update_plan, progress=steps)
    report["warnings"] = warnings
    report["bundle_id"] = new_main_id
    return signed_ipa, report


# ---------------------------------------------------------------------------
# Self-verification (no Apple trust — device install is the only oracle)
# ---------------------------------------------------------------------------

def _parse_code_directory(cd_bytes):
    if len(cd_bytes) < 88:
        raise BoundaryError("CodeDirectory too small")
    magic, length, version = struct.unpack_from(">III", cd_bytes, 0)
    if magic != codesign.CSMAGIC_CODEDIRECTORY:
        raise BoundaryError("Bad CodeDirectory magic")
    if length != len(cd_bytes) or version != codesign.CODEDIRECTORY_VERSION_EXECSEG:
        raise BoundaryError("Bad CodeDirectory length or version")
    (flags, hash_offset, ident_offset, n_special, n_code, code_limit,
     ) = struct.unpack_from(">IIIIII", cd_bytes, 12)
    hash_size, hash_type = cd_bytes[36], cd_bytes[37]
    team_offset = struct.unpack_from(">I", cd_bytes, 48)[0]
    exec_base, exec_limit, exec_flags = struct.unpack_from(">QQQ", cd_bytes, 64)
    ident_end = cd_bytes.index(b"\x00", ident_offset)
    ident = cd_bytes[ident_offset:ident_end].decode()
    team_end = cd_bytes.index(b"\x00", team_offset)
    team = cd_bytes[team_offset:team_end].decode()
    special_start = team_offset + len(team) + 1
    special_hashes = []
    for i in range(n_special):
        start = special_start + i * hash_size
        special_hashes.append(cd_bytes[start:start + hash_size])
    page_hashes = []
    for i in range(n_code):
        start = hash_offset + i * hash_size
        page_hashes.append(cd_bytes[start:start + hash_size])
    return {
        "magic": magic, "length": length, "version": version,
        "hash_offset": hash_offset, "ident_offset": ident_offset,
        "n_special": n_special, "n_code": n_code, "code_limit": code_limit,
        "hash_size": hash_size, "hash_type": hash_type,
        "team_offset": team_offset, "exec_base": exec_base,
        "exec_limit": exec_limit, "exec_flags": exec_flags,
        "identifier": ident, "team": team,
        "special_hashes": special_hashes, "page_hashes": page_hashes,
    }


def _verify_macho_signature(data, node, info_plist, code_resources, team_id):
    """Recompute every hash in the SHA256 primary from final bytes."""
    if len(data) < 28:
        raise BoundaryError("Mach-O too small to verify")
    magic = struct.unpack_from("<I", data, 0)[0]
    if data[:4] == struct.pack(">I",codesign.FAT_MAGIC):
        arches = codesign._parse_fat_arches(data)
        certificates={_verify_macho_signature(data[a['offset']:a['offset']+a['size']],node,info_plist,code_resources,team_id) for a in arches}
        if len(certificates)!=1:raise BoundaryError("Fat Mach-O signer mismatch")
        return certificates.pop()
    if magic not in (codesign.MH_MAGIC, codesign.MH_MAGIC_64):
        raise BoundaryError("Not a Mach-O file")
    header_size = 32 if magic == codesign.MH_MAGIC_64 else 28
    filetype = struct.unpack_from("<I", data, 12)[0]
    is_executable = filetype == codesign.MH_EXECUTE
    ncmds = struct.unpack_from("<I", data, 16)[0]
    offset = header_size
    sig_off = sig_len = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, offset)
        if cmd == codesign.LC_CODE_SIGNATURE:
            sig_off, sig_len = struct.unpack_from("<II", data, offset + 8)
            break
        if cmdsize < 8:
            break
        offset += cmdsize
    if sig_off is None:
        raise BoundaryError("No LC_CODE_SIGNATURE in %s" % node.id)
    sig = data[sig_off:sig_off + sig_len]
    if len(sig) < 12 or struct.unpack_from(">I", sig, 0)[0] != codesign.CSMAGIC_EMBEDDED_SIGNATURE:
        raise BoundaryError("Bad superblob magic")
    total_len, count = struct.unpack_from(">II", sig, 4)
    if total_len > len(sig) or count > 1024:
        raise BoundaryError("Bad superblob length")
    blobs = {}
    for i in range(count):
        slot, blob_off = struct.unpack_from(">II", sig, 12 + i * 8)
        blob_len = struct.unpack_from(">I", sig, blob_off + 4)[0]
        blobs[slot] = sig[blob_off:blob_off + blob_len]
    if codesign.CSSLOT_CODEDIRECTORY not in blobs:
        raise BoundaryError("Superblob has no primary CodeDirectory")
    if codesign.CSSLOT_ALTERNATE_CODEDIRECTORIES in blobs:
        raise BoundaryError("Unexpected alternate CodeDirectory in modern signature")
    if codesign.CSSLOT_ENTITLEMENTS in blobs and codesign.CSSLOT_DER_ENTITLEMENTS in blobs:
        from .integrity import der_entitlements
        if der_entitlements(blobs[codesign.CSSLOT_DER_ENTITLEMENTS][8:]) != plistlib.loads(blobs[codesign.CSSLOT_ENTITLEMENTS][8:]):
            raise BoundaryError("DER entitlements do not match XML")
    code_limit = sig_off
    page_hashes = codesign.hash_code_pages(data, code_limit)
    for slot, algorithm in ((codesign.CSSLOT_CODEDIRECTORY, "sha256"),):
        cd = _parse_code_directory(blobs[slot])
        if cd["identifier"] != node.id:
            raise BoundaryError("CodeDirectory identifier does not match bundle")
        if cd["team"] != team_id:
            raise BoundaryError("CodeDirectory team mismatch")
        if cd["code_limit"] != code_limit:
            raise BoundaryError("CodeDirectory codeLimit mismatch")
        # Page hashes.
        for i, (sha1, sha256) in enumerate(page_hashes):
            expected = sha1 if algorithm == "sha1" else sha256
            if cd["page_hashes"][i] != expected:
                raise BoundaryError("Page hash mismatch in %s" % node.id)
        # Special slots, stored highest-first.
        special = cd["special_hashes"]
        zero = b"\x00" * cd["hash_size"]
        def digest(payload):
            return hashlib.new(algorithm, payload).digest()
        idx = 0
        if is_executable:
            der_blob = blobs.get(codesign.CSSLOT_DER_ENTITLEMENTS)
            if der_blob is None:
                raise BoundaryError("Executable has no DER entitlements slot")
            if special[idx] != digest(der_blob):
                raise BoundaryError("DER entitlements hash mismatch")
            idx += 1
            if special[idx] != zero:
                raise BoundaryError("Slot 6 is not zero")
            idx += 1
        if cd["n_special"] > 2:
            ent_blob = blobs.get(codesign.CSSLOT_ENTITLEMENTS)
            if ent_blob is None:
                raise BoundaryError("Missing entitlements slot")
            if special[idx] != digest(ent_blob):
                raise BoundaryError("Entitlements hash mismatch")
            idx += 1
            if special[idx] != zero:
                raise BoundaryError("Slot 4 is not zero")
            idx += 1
            if code_resources is not None:
                if special[idx] != digest(code_resources):
                    raise BoundaryError("CodeResources hash mismatch")
            elif special[idx] != zero:
                raise BoundaryError("CodeResources slot is not zero")
            idx += 1
        req_blob = blobs.get(codesign.CSSLOT_REQUIREMENTS)
        if req_blob is None:
            raise BoundaryError("Missing requirements slot")
        if special[idx] != digest(req_blob):
            raise BoundaryError("Requirements hash mismatch")
        idx += 1
        if info_plist is not None:
            if special[idx] != digest(info_plist):
                raise BoundaryError("Info.plist hash mismatch")
        elif special[idx] != zero:
            raise BoundaryError("Info.plist slot is not zero")
    # CMS self-check over the sole emitted SHA256 CodeDirectory.
    if codesign.CSSLOT_SIGNATURESLOT not in blobs:
        raise BoundaryError("Superblob has no CMS slot")
    cms_blob = blobs[codesign.CSSLOT_SIGNATURESLOT]
    if len(cms_blob) < 8 or struct.unpack_from(">I", cms_blob, 0)[0] != codesign.CSMAGIC_BLOBWRAPPER:
        raise BoundaryError("Bad CMS blob wrapper")
    cms_len = struct.unpack_from(">I", cms_blob, 4)[0]
    cms = cms_blob[8:cms_len]
    code_directories = [
        {"algorithm": "sha256", "bytes": blobs[codesign.CSSLOT_CODEDIRECTORY]},
    ]
    signer_der = verify_cms(cms, code_directories)
    return signer_der


def verify_signed_ipa(ipa_path, expected_bundle, identity, profiles, update_plan=None,
                      progress=None):
    """Full self-verification of a signed IPA. Raises on any failure."""
    ipa_path = Path(ipa_path)
    steps = as_signing_progress(progress)
    with signing_reason_scope("zip"):
        archive.inspect_ipa(ipa_path, expected_bundle, download_only=True)
    with tempfile.TemporaryDirectory() as tmp:
        extract_dir = Path(tmp) / "extracted"
        extract_dir.mkdir()
        with signing_reason_scope("zip"):
            archive.extract_ipa(ipa_path, extract_dir,
                                tick=lambda i, n: steps.tick("verifying, extracting file %d/%d" % (i, n)))
        app_root = next(extract_dir.glob("Payload/*.app"))
        nodes = inventory(app_root)
        signer_ders = set()
        main_profile = parse_mobileprovision(profiles[expected_bundle])
        team_id = main_profile.team_identifier
        if not isinstance(team_id,str) or not team_id:
            raise BoundaryError("Missing profile team")
        for number, node in enumerate(nodes, 1):
            role = ("main" if node.path == app_root else
                    "framework" if node.framework else _bundle_role(node.path, False))
            steps.say("verifying bundle %d/%d (%s)" % (number, len(nodes), role))
            with signing_bundle(number, len(nodes), role):
                exe_path = node.executable()
                data = exe_path.read_bytes()
                info_plist = (node.path / "Info.plist").read_bytes()
                if plistlib.loads(info_plist).get("CFBundleIdentifier") != node.id:
                    raise BoundaryError("Bundle Info.plist identity mismatch")
                cr_path = (node.path / coderesources.CODE_SIGNATURE_DIR
                           / coderesources.CODE_RESOURCES_FILE)
                code_resources = cr_path.read_bytes() if cr_path.exists() else None
                signer_der = _verify_macho_signature(
                    data, node, info_plist, code_resources, team_id)
                if signer_der != identity.cert_der:
                    raise BoundaryError("Signer certificate does not match selected identity")
                from .integrity import macho, resource_coverage
                macho(data,node.id,team_id,info_plist,code_resources,identity.cert_der)
                signer_ders.add(signer_der)
                # CodeResources re-hash from disk.
                if code_resources is not None:
                    resources = plistlib.loads(code_resources)
                    nested_executables = {os.path.relpath(n.executable(),node.path).replace(os.sep,"/")
                                          for n in nodes if n.path != node.path and node.path in n.path.parents}
                    resource_coverage(node.path,plistlib.loads(info_plist)["CFBundleExecutable"],nested_executables,resources)
                    for section in ("files", "files2"):
                        for rel, entry in resources.get(section, {}).items():
                            target = node.path / rel
                            if not target.exists():
                                raise BoundaryError(
                                    "CodeResources lists missing file %s" % rel)
                            steps.tick("verifying bundle %d/%d (%s) resources" % (number, len(nodes), role))
                            h = coderesources.hash_bundle_file(node.path, target)
                            if isinstance(entry, dict):
                                if entry.get("hash") != h.sha1:
                                    raise BoundaryError(
                                        "CodeResources SHA-1 mismatch for %s" % rel)
                                if section == "files2" and entry.get("hash2") != h.sha256:
                                    raise BoundaryError(
                                        "CodeResources SHA-256 mismatch for %s" % rel)
                            elif entry != h.sha1:
                                raise BoundaryError(
                                    "CodeResources SHA-1 mismatch for %s" % rel)
                # Profile checks for non-framework nodes.
                if not node.framework:
                    profile_bytes = profiles.get(node.id)
                    if profile_bytes is None:
                        raise BoundaryError("No profile for %s at verify time" % node.id)
                    if (node.path / "embedded.mobileprovision").read_bytes() != profile_bytes:
                        raise BoundaryError("Embedded provisioning profile does not match selected profile")
                    profile_id = node.id
                    if update_plan is not None:
                        from . import update
                        profile_id = update.profile_bundle(update_plan, node.id)
                        if profile_id != node.id:
                            update.require(profile_bytes == profiles.get(profile_id))
                        parsed = validate_profile(
                            profile_bytes, identity.cert_der, update_plan['udid'],
                            team_id, profile_id)
                    else:
                        parsed = parse_mobileprovision(profile_bytes)
                    if parsed.team_identifier != team_id:
                        raise BoundaryError("Profile team mismatch")
                    source_ent = parsed.entitlements
                    actual_ent = codesign.read_entitlements(data)
                    if update_plan is not None:
                        expected_component=update_plan['components'].get(node.id)
                        if expected_component is None or actual_ent != expected_component['entitlements']:
                            raise BoundaryError("Final update entitlements differ from selected signing identity")
                        from .update import requested
                        requested(update_plan,node.id,parsed.entitlements)
                    expected_appid = (setup_profile_prefix(parsed) if node.id=="com.alaa.mirsa.setup" else team_id)+"."+node.id
                    if update_plan is not None:
                        expected_appid = expected_component['entitlements'].get("application-identifier")
                        update.require(expected_appid == team_id+"."+profile_id)
                    if actual_ent.get("application-identifier") != expected_appid or source_ent.get("application-identifier") != expected_appid:
                        raise BoundaryError("Entitlement application identifier mismatch")
                    if source_ent.get("com.apple.developer.team-identifier") != team_id or actual_ent.get("com.apple.developer.team-identifier") != team_id:
                        raise BoundaryError("Entitlement team mismatch")
                    if type(source_ent.get("get-task-allow")) is not bool or actual_ent.get("get-task-allow") is not source_ent.get("get-task-allow"):
                        raise BoundaryError("Entitlement debugging permission mismatch")
                    if signer_der not in parsed.developer_certificates:
                        raise BoundaryError(
                            "Signer certificate is not in %s profile" % node.id)
        # Loose Swift/runtime dylibs are signed code too, not just sealed resources.
        from types import SimpleNamespace
        libraries = sorted(app_root.rglob('*.dylib'))
        for number, library in enumerate(libraries, 1):
            steps.tick("verifying loose library %d/%d" % (number, len(libraries)))
            raw=library.read_bytes()
            actual=_verify_macho_signature(raw,SimpleNamespace(id=library.name),None,None,team_id)
            if actual!=identity.cert_der:raise BoundaryError("Loose library signer mismatch")
            macho(raw,library.name,team_id,None,None,identity.cert_der)
            signer_ders.add(actual)
    if update_plan is not None and {n.id for n in nodes if not n.framework} != set(update_plan['components']):
        raise BoundaryError("Final update component set differs from installed identity")
    if len(signer_ders) != 1:
        raise BoundaryError("Inconsistent signer certificates across bundles")
    return {"signer_der": next(iter(signer_ders)), "verified": True}
