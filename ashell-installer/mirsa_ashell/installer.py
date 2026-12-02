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

Part 6 splits the pipeline so the wizard can show Sign and Install as
separate steps with their own buttons: sign_mirsa_ipa() produces the
signed IPA (handoff embedded) and keeps it under the private directory
until install_signed_ipa() uploads it; install_mirsa() is the same two
phases back-to-back (the headless `mirsa install` path) and deletes the
signed IPA in all cases.
"""
import shutil
import tempfile
from pathlib import Path

from . import archive, sign
from .errors import BoundaryError
from .handoff import (HANDOFF_NAME, PAIRING_NAME, remove_orphaned_workspaces,
                      serialize, transient_workspace)

# The signed IPA (handoff embedded) produced by the Sign step, kept under
# the private directory until the Install step uploads it, then deleted.
SIGNED_IPA_NAME = "Mirsa-signed.ipa"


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


def sign_mirsa_ipa(account, password, provision_result, ipa_path,
                   private_directory, *, pairing_plist, udid, progress=None,
                   secret_bundle_approved=False):
    """Sign phase (Parts 4+5): sign the Mirsa IPA with the handoff embedded.

    Returns {"signed_ipa": Path, "bundle_id": str, "warnings": [...]}.
    The signed IPA is written under the private directory (it embeds the
    handoff secrets) and must be deleted after the Install step, success
    or failure. The transient workspace (handoff files + app copy) is
    deleted on exit either way.
    """
    if not secret_bundle_approved:
        raise BoundaryError("Explicit private secret-in-IPA handoff approval required")
    # AppleAccount has no persistent state attribute; a completed SRP
    # exchange (login() returned logged_in) leaves spd set until drop().
    if getattr(account, "spd", None) is None:
        raise BoundaryError("Apple account is not logged in")
    if not getattr(provision_result, "profiles", None):
        raise BoundaryError("No provisioning profiles; run Part 3 first")
    ipa_path = Path(ipa_path)
    if not ipa_path.is_file():
        raise BoundaryError("Mirsa IPA is missing")
    if not isinstance(pairing_plist, (bytes, bytearray)) or not pairing_plist:
        raise BoundaryError("Pairing file is required for handoff")
    if not isinstance(udid, str) or len(udid) != 40:
        raise BoundaryError("Device UDID is required for signing")

    private_directory = Path(private_directory)
    remove_orphaned_workspaces(private_directory)
    material = build_handoff_material(account, password, provision_result,
                                      pairing_plist)
    identity = sign.SigningIdentity(provision_result.private_key_der,
                                    provision_result.certificate.cert_der)
    profiles = {ident: prof.encoded_profile
                for ident, prof in provision_result.profiles.items()}
    team_id = provision_result.team.team_id
    signed_ipa = private_directory / SIGNED_IPA_NAME
    signed_ipa.unlink(missing_ok=True)

    with tempfile.TemporaryDirectory(prefix="mirsa-extract-") as tmp:
        extract_dir = Path(tmp) / "extracted"
        archive.extract_ipa(ipa_path, extract_dir)
        app_root = next(extract_dir.glob("Payload/*.app"))
        with transient_workspace(private_directory, app_root, material,
                                 secret_bundle_approved=True) as work:
            app = work["app"]
            new_main_id, warnings = sign.sign_app_dir(
                app, identity, profiles, team_id, udid)
            # Re-pack the signed app as Mirsa-signed.ipa under the private
            # directory (outside the workspace, so it survives the
            # workspace cleanup until the Install step): move it under
            # Payload/ first.
            payload_dir = work["workspace"] / "Payload"
            payload_dir.mkdir()
            shutil.move(str(app), str(payload_dir / "Mirsa.app"))
            archive.repack_ipa(work["workspace"], signed_ipa)
            if progress is not None:
                progress("sign", 100)
    return {"signed_ipa": signed_ipa, "bundle_id": new_main_id,
            "warnings": list(warnings)}


def install_signed_ipa(device_session, signed_ipa, *, progress=None):
    """Install phase (Part 5): upload + install an already-signed IPA.

    Returns the installation_proxy completion dict.
    """
    if getattr(device_session, "udid", None) is None:
        raise BoundaryError("Pair and open device services first")
    if getattr(device_session, "pairing_file", None) is None:
        raise BoundaryError("No pairing file for this device session")
    signed_ipa = Path(signed_ipa)
    if not signed_ipa.is_file():
        raise BoundaryError("Signed Mirsa IPA is missing; sign first")
    if progress is not None:
        progress("upload", 0)
    result = device_session.install_ipa(
        signed_ipa,
        upload_progress=(lambda done, total: progress("upload", done, total)
                         if progress is not None else None),
        install_progress=(lambda pct: progress("install", pct)
                          if progress is not None else None))
    return dict(result)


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
    if getattr(device_session, "udid", None) is None:
        raise BoundaryError("Pair and open device services first")
    if getattr(device_session, "pairing_file", None) is None:
        raise BoundaryError("No pairing file for this device session")
    signed = None
    try:
        signed = sign_mirsa_ipa(
            account, password, provision_result, ipa_path, private_directory,
            pairing_plist=device_session.pairing_file.to_bytes(),
            udid=device_session.udid, progress=progress,
            secret_bundle_approved=secret_bundle_approved)
        result = install_signed_ipa(device_session, signed["signed_ipa"],
                                    progress=progress)
        result["bundle_id"] = signed["bundle_id"]
        result["warnings"] = signed["warnings"]
        return result
    finally:
        if signed is not None:
            Path(signed["signed_ipa"]).unlink(missing_ok=True)
