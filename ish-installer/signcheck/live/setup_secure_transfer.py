"""Setup-only transfer material preparation. No session, password, SPD or tokens.
Call from the approved Setup signing path after sign.verify_signed_ipa succeeds.
iSH retains its pre-existing signing identity for renewal. Never delete user keys.
"""
import base64
import json
import os
import plistlib
import re
import stat
import zipfile
from pathlib import Path
from mirsa_ashell import provisioning as p, sign
from mirsa_ashell.mobileprovision import parse_mobileprovision
from mirsa_ashell.errors import BoundaryError

BUNDLE = "com.alaa.mirsa.setup"
MAX_INPUT = 2 * 1024 * 1024

def _require(ok):
    if not ok:
        raise BoundaryError("Setup secure transfer material rejected")

def _pairing(path):
    # The caller passes its current approved ~/.mirsa/pairing.plist only.
    path = Path(path)
    _require(path.name == "pairing.plist")
    parent = path.parent.lstat()
    _require(stat.S_ISDIR(parent.st_mode) and parent.st_uid == os.getuid() and parent.st_mode & 0o077 == 0)
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as f:
        m = os.fstat(f.fileno())
        _require(stat.S_ISREG(m.st_mode) and m.st_uid == os.getuid() and m.st_nlink == 1 and m.st_mode & 0o077 == 0 and 0 < m.st_size <= 1024 * 1024)
        data = bytearray(f.read(1024 * 1024 + 1))
    _require(len(data) <= 1024 * 1024)
    return data

def prepare(signed_setup, key, certificate_der, email, actual_udid, pairing_path, output, progress=None):
    """Allowlisted current identity only. Derive expected team/prefix from just-signed IPA.
    Does not accept team/prefix supplied by a launcher or a challenge.
    Native sender independently compares pairing bytes with authenticated current record.
    """
    _require(isinstance(email, str) and 0 < len(email) <= 254 and "@" in email and not any(ord(c)<32 or ord(c)==127 for c in email))
    _require(isinstance(actual_udid, str) and re.fullmatch(r"[0-9A-Fa-f-]{1,64}",actual_udid) is not None)
    _require(isinstance(certificate_der, bytes) and 0 < len(certificate_der) <= 65536)
    with zipfile.ZipFile(signed_setup) as z:
        infos=[i for i in z.infolist() if i.filename.startswith("Payload/") and i.filename.count("/")==2 and i.filename.endswith(".app/Info.plist")]
        _require(len(infos)==1 and infos[0].file_size<=65536)
        info=plistlib.loads(z.read(infos[0]))
        _require(info.get("CFBundleIdentifier")==BUNDLE and not info.get("UIFileSharingEnabled",False))
        profile_name=infos[0].filename.rsplit("/",1)[0]+"/embedded.mobileprovision"
        _require(z.getinfo(profile_name).file_size<=4*1024*1024)
        profile_blob=z.read(profile_name)
    profile=parse_mobileprovision(profile_blob)
    profile_data=profile.plist
    teams=profile_data.get("TeamIdentifier")
    prefixes=profile_data.get("ApplicationIdentifierPrefix")
    _require(isinstance(teams,list) and len(teams)==1 and isinstance(teams[0],str) and re.fullmatch(r"[A-Za-z0-9]{10}",teams[0]) is not None)
    _require(isinstance(prefixes,list) and len(prefixes)==1 and isinstance(prefixes[0],str) and re.fullmatch(r"[A-Za-z0-9]{1,64}",prefixes[0]) is not None)
    team,prefix=teams[0],prefixes[0]
    _require(profile_data.get("Entitlements",{}).get("application-identifier")==prefix+"."+BUNDLE)
    _require(certificate_der in profile_data.get("DeveloperCertificates",[]) and actual_udid in profile_data.get("ProvisionedDevices",[]))
    key_der=bytearray(p.private_key_to_der(key))
    pairing=bytearray()
    wire=bytearray()
    try:
        _require(0 < len(key_der)<=16384)
        identity=sign.SigningIdentity(bytes(key_der),certificate_der)
        # Uses maintained existing full code signature + profile verification; no caller identity bypass.
        sign.verify_signed_ipa(signed_setup,BUNDLE,identity,{BUNDLE:profile_blob},progress=progress)
        pairing=_pairing(pairing_path)
        paired=plistlib.loads(pairing)
        _require(isinstance(paired,dict) and paired.get("mirsa_schema")==2)
        b64=lambda b:base64.b64encode(b).decode("ascii")
        data=dict(schema=1,email=email,team=team,prefix=prefix,bundle=BUNDLE,device_udid=actual_udid,
                  certificate_der=b64(certificate_der),private_key_pkcs8=b64(key_der),pairing_plist=b64(pairing))
        wire=bytearray(json.dumps(data,separators=(",",":"),ensure_ascii=True).encode("ascii"))
        _require(len(wire)<=MAX_INPUT)
        # Immutable Python strings cannot be reliably erased, keep this scope short and never log them.
        del data
        out=Path(output)
        parent=out.parent.lstat()
        _require(stat.S_ISDIR(parent.st_mode) and parent.st_uid==os.getuid() and parent.st_mode&0o077==0)
        fd=os.open(out,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
        try:
            with os.fdopen(fd,"wb") as f:
                os.fchmod(f.fileno(),0o600)
                f.write(wire)
                f.flush()
                os.fsync(f.fileno())
        except BaseException:
            out.unlink(missing_ok=True)
            raise
        return out
    finally:
        key_der[:]=b"\0"*len(key_der)
        pairing[:]=b"\0"*len(pairing)
        wire[:]=b"\0"*len(wire)

def send_prepared(binary, prepared_input, device_command):
    """Foreground operation only, no auto retry or polling.
    User opens Setup once, returns to iSH, explicitly transfers, then returns to Setup.
    Delete ONLY our generated transfer input, never existing key/session/pairing files.
    """
    try:
        return device_command([str(binary),"--setup-secure-transfer",str(prepared_input)])
    finally:
        Path(prepared_input).unlink(missing_ok=True)
