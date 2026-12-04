"""Offline exact Setup upload guard, no auth/device/network or secret inputs."""
import hashlib,plistlib,sys,zipfile
from pathlib import Path
from types import SimpleNamespace
sys.path.insert(0,str(Path(__file__).resolve().parent/"vendor"))
from mirsa_ashell import sign
from mirsa_ashell.errors import BoundaryError
BUNDLE="com.alaa.mirsa.setup"
def verify(ipa,snapshot):
 ipa,snapshot=Path(ipa),Path(snapshot)
 if ipa.is_symlink() or not 1024<=ipa.stat().st_size<=8*1024*1024:raise BoundaryError("Setup artifact")
 state=plistlib.loads(snapshot.read_bytes())
 if set(state)!={"udid","artifact_sha256","certificate_der","team","source_commit"} or state["source_commit"]!="376f723":raise BoundaryError("Setup metadata")
 if hashlib.sha256(ipa.read_bytes()).hexdigest()!=state["artifact_sha256"]:raise BoundaryError("Setup digest")
 with zipfile.ZipFile(ipa) as z:
  infos=[i for i in z.infolist() if i.filename.startswith("Payload/") and i.filename.count("/")==2 and i.filename.endswith(".app/Info.plist")]
  if len(infos)!=1 or infos[0].file_size>65536:raise BoundaryError("Setup layout")
  info=plistlib.loads(z.read(infos[0]))
  if info.get("CFBundleIdentifier")!=BUNDLE or info.get("UIFileSharingEnabled",False) or any(".appex/" in i.filename or ".framework/" in i.filename for i in z.infolist()):raise BoundaryError("Setup identity")
  name=infos[0].filename.rsplit("/",1)[0]+"/embedded.mobileprovision"
  if z.getinfo(name).file_size>4*1024*1024:raise BoundaryError("Setup profile")
  profile=z.read(name)
 sign.validate_profile(profile,state["certificate_der"],state["udid"],state["team"],BUNDLE)
 return sign.verify_signed_ipa(ipa,BUNDLE,SimpleNamespace(cert_der=state["certificate_der"]),{BUNDLE:profile})
if __name__=="__main__":
 try:
  if len(sys.argv)!=3:raise BoundaryError("arguments")
  verify(*sys.argv[1:])
 except Exception:
  sys.stderr.write("Setup artifact verification stopped\n");sys.exit(1)
