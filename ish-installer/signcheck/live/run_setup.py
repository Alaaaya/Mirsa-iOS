"""Opt-in local Setup install and foreground HPKE transfer. No URL/default artifact.
Never invoked by the existing Mirsa launcher. Review-only until separate approval.
"""
import argparse,datetime,hashlib,json,os,plistlib,re,stat,sys,tempfile,zipfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import run as r
import setup_secure_transfer as transfer
from mirsa_ashell.errors import BoundaryError
from mirsa_ashell.security import StateStore
from mirsa_ashell import provisioning as p,sign
from mirsa_ashell.certificate_choice import retrieve
from mirsa_ashell.provision_resume import preserve_key,profile_for
from mirsa_ashell.devsession import DeveloperSession
from mirsa_ashell.grandslam import AppleAccount
from mirsa_ashell.anisette import DirectoryKV,servers
from mirsa_tui import Prompt
BUNDLE=transfer.BUNDLE
SOURCE_COMMIT="376f723"
EXPECTED_SETUP_SHA256="c35274150a981641257f404d48457d2b28202e8c52f90b4af24dee52b7908e06"
def artifact(path,digest,metadata):
 path=Path(path);metadata=Path(metadata)
 if re.fullmatch(r"[a-fA-F0-9]{64}",digest or "") is None:raise BoundaryError("Explicit Setup SHA256 required")
 if path.is_symlink() or not path.is_file() or not 1024<=path.stat().st_size<=8*1024*1024:raise BoundaryError("Small Setup artifact required")
 if hashlib.sha256(path.read_bytes()).hexdigest()!=digest.lower():raise BoundaryError("Setup artifact hash mismatch")
 if metadata.is_symlink() or metadata.stat().st_size>4096:raise BoundaryError("Setup source metadata")
 data=json.loads(metadata.read_text())
 if set(data)!={"source_commit","artifact_sha256"} or data["source_commit"]!=SOURCE_COMMIT or data["artifact_sha256"]!=digest.lower():raise BoundaryError("Setup source pin mismatch")
 with zipfile.ZipFile(path) as z:
  infos=[i for i in z.infolist() if i.filename.startswith("Payload/") and i.filename.count("/")==2 and i.filename.endswith(".app/Info.plist")]
  if len(infos)!=1 or infos[0].file_size>65536:raise BoundaryError("Setup layout")
  info=plistlib.loads(z.read(infos[0]))
  if info.get("CFBundleIdentifier")!=BUNDLE or info.get("UIFileSharingEnabled",False):raise BoundaryError("Setup identity")
  if any(".appex/" in i.filename or ".framework/" in i.filename for i in z.infolist()):raise BoundaryError("Small standalone Setup required")
 return path
def confirm_transfer():
 # Cancel-first explicit foreground boundary. No timer, background poll or autorun.
 r.progress("تسجيل Apple والبناء خلصوا قبل فتح Setup. افتح Mirsa Setup ليجهّز الاستقبال، وبعدها ارجع فوراً لـ iSH للإرسال المشفّر. عندك 10 دقائق من فتح Setup، وضمنها لازم ترجع تفتحه ليستورد البيانات. مو 10 دقائق للإرسال لحاله. إذا الوقت ما بكفّي رح نوقف بدون إعادة تلقائية.")
 answer=r.choice_prompt(Prompt("رجعت من Mirsa Setup وبدك ترسل الشهادة والمفتاح والاقتران المشفّرين مرة واحدة؟",kind="choice",options=(("إلغاء","cancel"),("إرسال مشفّر","transfer"))))
 if answer!="transfer":raise BoundaryError("Setup transfer cancelled; no transfer performed")
def finish_transfer(signed,key,cert,email,udid,binary,work):
 confirm_transfer()
 local=Path(work)/"setup-transfer-input.json"
 try:
  transfer.prepare(signed,key,cert,email,udid,Path.home()/".mirsa"/"pairing.plist",local)
  transfer.send_prepared(binary,local,r.device_command)
 finally:
  if os.path.lexists(local):local.unlink()
 r.progress("وصل الظرف المشفّر. ارجع فوراً وافتح Mirsa Setup ليستورد البيانات قبل انتهاء مهلة الـ 10 دقائق من فتحه الأول. الاستيراد على الجهاز لسا مو مؤكّد، وما في إعادة تلقائية.")
def main(args):
 if args.setup_ipa_sha256.lower()!=EXPECTED_SETUP_SHA256:raise BoundaryError("Immutable reviewed Setup IPA required")
 ipa=artifact(args.setup_ipa,args.setup_ipa_sha256,args.setup_metadata)
 if re.fullmatch(r"approved-once-[A-Za-z0-9-]{4,100}",args.approved_attempt or "") is None:raise BoundaryError("One separately approved attempt required")
 if not sys.stdin.isatty():raise BoundaryError("Local interactive iSH required")
 private=Path.home()/".mirsa"/"signcheck";store=StateStore(private)
 binary=r.ROOT/"mirsa-test-install-i386"
 # Pins are local review/build output, never updated/downloaded by this route.
 pins=json.loads((r.ROOT/"vendor-pins.json").read_text())
 for entry in pins["files"]:
  path=Path(entry["path"])
  if path.is_absolute() or ".." in path.parts:raise BoundaryError("Invalid payload pin")
  if hashlib.sha256((r.ROOT/path).read_bytes()).hexdigest()!=entry["sha256"]:raise BoundaryError("Vendored source hash mismatch")
 with store.locked(),tempfile.TemporaryDirectory(prefix="setup-",dir=private) as work:
  work=Path(work);device_file=work/"device.plist"
  marker=private/"apple-login-attempted"
  if marker.exists():raise BoundaryError("Approved Apple attempt already consumed; no retry")
  r.device_command([str(binary),"--setup-info",str(device_file)])
  if device_file.is_symlink() or device_file.stat().st_size>65536:raise BoundaryError("Device metadata")
  device=plistlib.loads(device_file.read_bytes());udid=device.get("udid")
  if not isinstance(udid,str) or re.fullmatch(r"[0-9a-fA-F-]{20,64}",udid) is None:raise BoundaryError("Device identity")
  server=r.select_anisette_server(servers())
  r.progress("External attestation service");r.progress(server)
  r.progress("This service sees your IP and device attestation, not password, token or verification code.")
  provider=r.NoResyncProvider(server,DirectoryKV(private/"anisette"/hashlib.sha256(server.encode()).hexdigest()))
  client=provider.get_client_info()
  gs=r.NoRetryGrandSlam(client_info=client.get("client_info",""),user_agent=client.get("user_agent",""))
  if not provider.state.is_provisioned():provider.provision(gs)
  provider.get_anisette_data()
  email,password=r.credential_form();email=email.strip()
  if "@" not in email or len(email)>254 or not password:raise BoundaryError("Invalid credentials")
  # SAME irreversible one-attempt marker as the existing Mirsa flow. Never clear it.
  r.private_write(marker,b"One approved local sign-in attempt consumed. Do not retry without new approval.\n")
  account=AppleAccount(email,provider,gs)
  try:
   r.login_once(account,password)
   token=account.get_app_token()
   session=DeveloperSession(provider.get_anisette_data,token.token,account.spd["adsid"])
   session.client_info=client.get("client_info","")
   teams=p.list_teams(session)
   if len(teams)!=1:raise BoundaryError("Cannot choose one Setup signing team")
   team=teams[0];keyfile=private/"signing-key.der"
   if keyfile.exists():
    m=keyfile.lstat()
    if not stat.S_ISREG(m.st_mode) or m.st_uid!=os.getuid() or m.st_mode&0o077:raise BoundaryError("Unsafe signing key")
    key=p.load_private_key(keyfile.read_bytes())
   else:
    key=p.generate_private_key();r.private_write(keyfile,p.private_key_to_der(key))
   cert,key=retrieve(session,team,key,Path.home(),r.timed_choice_prompt)
   preserve_key(private,key)
   p.ensure_device_registered(session,team,"Mirsa Setup iPhone",udid)
   appids=p.register_app_ids(session,team,{BUNDLE:"Mirsa Setup"})
   profile=profile_for(private,session,team,appids[BUNDLE],cert,udid,BUNDLE)
   identity=sign.SigningIdentity(p.private_key_to_der(key),cert.cert_der)
   signed,report=sign.sign_ipa(ipa,identity,{BUNDLE:profile},team.team_id,udid,work/"signed",progress=sign.SigningProgress(r.progress),setup_identity=True,setup_keychain_groups=device.get("setup_keychain_groups"))
   if report.get("bundle_id")!=BUNDLE:raise BoundaryError("Setup signed bundle mismatch")
   sign.verify_signed_ipa(signed,BUNDLE,identity,{BUNDLE:profile})
   snapshot=work/"verified-setup.plist"
   r.private_write(snapshot,plistlib.dumps(dict(udid=udid,artifact_sha256=hashlib.sha256(Path(signed).read_bytes()).hexdigest(),certificate_der=cert.cert_der,team=team.team_id,source_commit=SOURCE_COMMIT)))
   r.device_command([str(binary),"--install-setup-verified",str(signed),str(snapshot)])
   # EXACT same cert/key used to sign Setup, never retrieve/create a second identity.
   finish_transfer(signed,key,cert.cert_der,email,udid,binary,work)
  finally:
   password=None;account.drop()
def parser():
 ap=argparse.ArgumentParser(description="Explicit approved Setup install only. No download/default artifact.")
 ap.add_argument("--setup-ipa",required=True);ap.add_argument("--setup-ipa-sha256",required=True)
 ap.add_argument("--setup-metadata",required=True);ap.add_argument("--approved-attempt",required=True)
 return ap
if __name__=="__main__":
 try:main(parser().parse_args())
 except (Exception,KeyboardInterrupt):
  # No secrets, arbitrary paths, exception content or credential traceback.
  sys.stderr.write("Setup stopped. No automatic retry. Existing identity retained.\n");sys.exit(1)
