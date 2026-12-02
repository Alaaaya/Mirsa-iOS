"""Part 5 — Setup delivery: sign the Mirsa IPA with the handoff embedded,
then install it on the paired device.

Pipeline (all inside one transient_workspace, so the handoff files and the
signed IPA are deleted on success AND on failure):
  1. Clean orphaned workspaces left by a killed run.
  2. Build the Handoff material from Parts 2-4 (email + private key +
     certificate + pairing plist + password + anisette state).
  3. Extract the downloaded Mirsa IPA to a temp dir.
  4. transient_workspace: embed MirsaHandoff.json + MirsaHandoff-pairing.plist
     in the copied app, sign the app in place (Part 4), re-pack it as
     Mirsa-private.ipa under the workspace, upload + install via Part 1.
The password lives in RAM only and is handed to the handoff serializer;
it is never written to installer state, logs or HTTP responses.
"""
import shutil
import tempfile
from pathlib import Path

from . import archive, sign
from .errors import BoundaryError
from .handoff import (HANDOFF_NAME, PAIRING_NAME, remove_orphaned_workspaces,
                      serialize, transient_workspace)


def build_handoff_material(account, password, provision_result, pairing_plist):
    """Serialize the Setup handoff from Parts 2-4 results.

    account: logged-in AppleAccount (email + anisette provider).
    provision_result: Part 3 ProvisionResult (key + certificate).
    pairing_plist: the RpPairingFile bytes for this device.
    """
    email = getattr(account, "email", None)
    if not isinstance(email, str) or "@" not in email:
        raise BoundaryError("Apple account email is required for handoff")
    key_der = provision_result.private_key_der
    cert_der = provision_result.certificate.cert_der
    keychain_identifier = None
    adi_pb = None
    provider = getattr(account, "anisette", None)
    state = getattr(provider, "state", None) if provider is not None else None
    if state is not None and getattr(state, "adi_pb", None):
        keychain_identifier = state.keychain_identifier
        adi_pb = state.adi_pb
    return serialize(email, key_der, cert_der, pairing_plist,
                     password=password,
                     keychain_identifier=keychain_identifier,
                     adi_pb=adi_pb)


def install_mirsa(device_session, account, password, provision_result,
                  ipa_path, private_directory, *, progress=None,
                  secret_bundle_approved=False):
    """Full Part 5 install. Returns the installation_proxy completion dict.

    device_session: paired DeviceSession with open services (udid known).
    account: logged-in AppleAccount. password: Apple ID password (RAM only).
    provision_result: Part 3 ProvisionResult. ipa_path: downloaded Mirsa IPA.
    private_directory: the installer's private dir (holds the transient
    workspace; must be 0700 and owned by the current user).
    secret_bundle_approved: explicit user approval for the secret-in-IPA
    handoff. Without it, nothing is done.
    """
    if not secret_bundle_approved:
        raise BoundaryError("Explicit private secret-in-IPA handoff approval required")
    if getattr(device_session, "udid", None) is None:
        raise BoundaryError("Pair and open device services first")
    if getattr(device_session, "pairing_file", None) is None:
        raise BoundaryError("No pairing file for this device session")
    # AppleAccount has no persistent state attribute; a completed SRP
    # exchange (login() returned logged_in) leaves spd set until drop().
    if getattr(account, "spd", None) is None:
        raise BoundaryError("Apple account is not logged in")
    if not getattr(provision_result, "profiles", None):
        raise BoundaryError("No provisioning profiles; run Part 3 first")
    ipa_path = Path(ipa_path)
    if not ipa_path.is_file():
        raise BoundaryError("Mirsa IPA is missing")

    private_directory = Path(private_directory)
    remove_orphaned_workspaces(private_directory)
    pairing_plist = device_session.pairing_file.to_bytes()
    material = build_handoff_material(account, password, provision_result,
                                      pairing_plist)
    identity = sign.SigningIdentity(provision_result.private_key_der,
                                    provision_result.certificate.cert_der)
    profiles = {ident: prof.encoded_profile
                for ident, prof in provision_result.profiles.items()}
    team_id = provision_result.team.team_id
    udid = device_session.udid

    with tempfile.TemporaryDirectory(prefix="mirsa-extract-") as tmp:
        extract_dir = Path(tmp) / "extracted"
        archive.extract_ipa(ipa_path, extract_dir)
        app_root = next(extract_dir.glob("Payload/*.app"))
        with transient_workspace(private_directory, app_root, material,
                                 secret_bundle_approved=True) as work:
            app = work["app"]
            signed_ipa = work["signed_ipa"]
            new_main_id, warnings = sign.sign_app_dir(
                app, identity, profiles, team_id, udid)
            # Re-pack the signed app as Mirsa-private.ipa under the
            # workspace: move it under Payload/ first.
            payload_dir = work["workspace"] / "Payload"
            payload_dir.mkdir()
            shutil.move(str(app), str(payload_dir / "Mirsa.app"))
            archive.repack_ipa(work["workspace"], signed_ipa)
            if progress is not None:
                progress("upload", 0)
            result = device_session.install_ipa(
                signed_ipa,
                upload_progress=(lambda done, total: progress("upload", done, total)
                                 if progress is not None else None),
                install_progress=(lambda pct: progress("install", pct)
                                  if progress is not None else None))
            result = dict(result)
            result["bundle_id"] = new_main_id
            result["warnings"] = warnings
            return result
