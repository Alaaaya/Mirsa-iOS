"""Opt-in local Setup install and foreground HPKE transfer. No URL/default artifact.
Never invoked by the existing Mirsa launcher. Review-only until separate approval.
"""
import argparse,datetime,hashlib,json,os,plistlib,re,stat,sys,tempfile,zipfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
# Snapshot of the existing deployed core vocabulary, not permission to expand it.
REPORT_SUBSTAGES=frozenset(('afc-checkin', 'afc-cleanup', 'afc-close', 'afc-connect', 'afc-open', 'afc-read-local', 'afc-staging', 'afc-write', 'apptokens', 'apptokens-decrypt', 'apptokens-fields', 'apptokens-parse', 'apptokens-response', 'auth-status', 'cpd', 'dependency-preflight', 'developer-add-appid', 'developer-add-device', 'developer-appids', 'developer-bundle', 'developer-certificate', 'developer-device', 'developer-download-profile', 'developer-headers', 'developer-key', 'developer-list-appids', 'developer-list-certificates', 'developer-list-devices', 'developer-list-teams', 'developer-profile', 'developer-request', 'developer-request-body', 'developer-response-parse', 'developer-response-status', 'developer-revoke-certificate', 'developer-select-team', 'developer-session', 'developer-submit-csr', 'device-identifier', 'device-snapshot-read', 'install-confirm', 'install-connection', 'install-helper', 'install-preflight', 'install-proxy-checkin', 'install-proxy-connect', 'install-request', 'install-service', 'install-status', 'install-total', 'install-validate', 'payload-download', 'payload-extraction', 'spd-aes-cbc', 'spd-decrypt', 'spd-input', 'spd-key-derive', 'spd-padding', 'spd-parse', 'spd-type', 'srp-client-proof', 'srp-complete', 'srp-init', 'srp-init-parse', 'srp-password-key', 'srp-server-proof', 'srp-setup', 'twofactor-numbers', 'twofactor-request', 'twofactor-verify', 'update-extension-identity', 'update-input', 'update-main-identity', 'update-snapshot'))
REPORT_CLASSES=frozenset(('AttributeError', 'BoundaryError', 'ConnectionError', 'ConnectionRefusedError', 'ConnectionResetError', 'DeveloperError', 'DeviceInstallError', 'Error', 'ExpatError', 'FileNotFoundError', 'HTTPError', 'HelperExit', 'IncompleteInstall', 'IndexError', 'InvalidFileException', 'InvalidTag', 'IsolationError', 'JSONDecodeError', 'KeyError', 'LocalValidationError', 'MalformedResponse', 'MissingService', 'ModuleNotFoundError', 'OSError', 'OperationError', 'OverflowError', 'PermissionError', 'RecursionError', 'ResponseLimit', 'SSLCertVerificationError', 'SSLError', 'TimeoutError', 'TransportError', 'TypeError', 'URLError', 'UnexpectedEOF', 'UnicodeDecodeError', 'UnsupportedAlgorithm', 'UnsupportedAppIdentifierPrefix', 'UnsupportedService', 'ValueError', 'gaierror'))
REASONS=frozenset({"invalid-arguments","artifact-digest","artifact-metadata","artifact-layout",
 "approval-check","state-permissions","payload-pins","attempt-consumed","device-probe-failed",
 "device-metadata","attestation-failed","credentials-refused","apple-auth-failed",
 "apple-token-failed","provisioning-failed","signing-failed","install-failed","transfer-failed",
 "dependency-import","interrupted","unexpected"})
# Import failures use the same fixed diagnostic envelope, never a traceback.
def report_failure(exc, stage="startup", substage="dependency-preflight"):
 summary="stage="+stage+" substage="+substage
 try:
  from mirsa_ashell.net import error_summary
  if "_mirsa_stage" not in vars(exc):exc._mirsa_stage=stage
  if "_mirsa_substage" not in vars(exc):exc._mirsa_substage=substage
  summary=error_summary(exc)
 except (Exception,KeyboardInterrupt):
  pass
 reason=vars(exc).get("_setup_reason","dependency-import" if substage=="dependency-preflight" else "unexpected")
 if reason not in REASONS:reason="unexpected"
 if isinstance(exc,KeyboardInterrupt):reason="interrupted"
 sys.stderr.write("Setup reason="+reason+"\n")
 sys.stderr.write("Setup stopped. No automatic retry. Existing identity retained.\n"+summary+"\n")
 try:
  from mirsa_ashell.installer_report import report_once
  # Existing intake excludes session-handoff and extended signing/AFC fields.
  # Retain the full safe detail locally, send ONLY its canonical core.
  fields=dict(token.split("=",1) for token in summary.split() if "=" in token)
  if fields.get("stage")=="session-handoff":fields["stage"]="device-install"
  if fields.get("substage") not in REPORT_SUBSTAGES:
   fields["substage"]="install-validate" if fields.get("stage")=="device-install" else "dependency-preflight"
  if fields.get("local_class") not in REPORT_CLASSES:fields["local_class"]="OSError"
  canonical=" ".join(key+"="+fields[key] for key in
                     ("stage","substage","local_class","protocol_error") if key in fields)
  report_once(canonical,emit=lambda text:sys.stderr.write(text+"\n"))
 except (Exception,KeyboardInterrupt):
  sys.stderr.write("تعذّر إرسال الخطأ لكات تلقائياً، ابعت التشخيص الظاهر هون.\n")

try:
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
 from mirsa_ashell.net import diagnostic_stage, diagnostic_substage
 from contextlib import contextmanager
except (Exception,KeyboardInterrupt,SystemExit) as exc:
 report_failure(exc)
 raise SystemExit(1) from None

@contextmanager
def step(stage,substage,reason="unexpected"):
 # Call sites use fixed reviewed vocabulary, never file/account/exception data.
 r.progress("Setup stage="+stage+" substage="+substage)
 if reason not in REASONS:raise ValueError("Invalid local diagnostic label")
 try:
  with diagnostic_stage(stage),diagnostic_substage(substage):yield
 except (Exception,KeyboardInterrupt,SystemExit) as exc:
  if "_setup_reason" not in vars(exc):exc._setup_reason=reason
  raise

BUNDLE=transfer.BUNDLE
SOURCE_COMMIT="376f723"
EXPECTED_SETUP_SHA256="c35274150a981641257f404d48457d2b28202e8c52f90b4af24dee52b7908e06"
def artifact(path,digest,metadata):
 with step("startup","signing-artifact-hash","artifact-digest"):
  path=Path(path);metadata=Path(metadata)
  if re.fullmatch(r"[a-fA-F0-9]{64}",digest or "") is None:raise BoundaryError("Explicit Setup SHA256 required")
  if path.is_symlink() or not path.is_file() or not 1024<=path.stat().st_size<=8*1024*1024:raise BoundaryError("Small Setup artifact required")
  if hashlib.sha256(path.read_bytes()).hexdigest()!=digest.lower():raise BoundaryError("Setup artifact hash mismatch")
 with step("startup","update-input","artifact-metadata"):
  if metadata.is_symlink() or metadata.stat().st_size>4096:raise BoundaryError("Setup source metadata")
  data=json.loads(metadata.read_text())
  if set(data)!={"source_commit","artifact_sha256"} or data["source_commit"]!=SOURCE_COMMIT or data["artifact_sha256"]!=digest.lower():raise BoundaryError("Setup source pin mismatch")
 with step("startup","signing-inventory","artifact-layout"):
  with zipfile.ZipFile(path) as z:
   infos=[i for i in z.infolist() if i.filename.startswith("Payload/") and i.filename.count("/")==2 and i.filename.endswith(".app/Info.plist")]
   if len(infos)!=1 or infos[0].file_size>65536:raise BoundaryError("Setup layout")
   info=plistlib.loads(z.read(infos[0]))
   if info.get("CFBundleIdentifier")!=BUNDLE or info.get("UIFileSharingEnabled",False):raise BoundaryError("Setup identity")
   if any(".appex/" in i.filename or ".framework/" in i.filename for i in z.infolist()):raise BoundaryError("Small standalone Setup required")
 return path
def device_command(args):
 # Same transport adapter, but decode Setup failures instead of losing stderr.
 try:
  if args[1]=="--install-setup-verified" and r._real_subprocess_run():
   live=r._Live(True)
   result=r.stream_helper(args,live.line,on_tick=live.tick)
   if result.returncode:
    raise r.subprocess.CalledProcessError(result.returncode,args,output=result.stdout,stderr=result.stderr)
   return None
  return r.device_command(args)
 except r.subprocess.CalledProcessError as exc:
  error=r.from_stderr(exc.stderr if isinstance(exc.stderr,str) else "")
  error._mirsa_stage={"--setup-info":"device-connection","--setup-secure-transfer":"session-handoff"}.get(args[1],"device-install")
  raise error from None
 except r.subprocess.TimeoutExpired:
  error=r.InstallError("install-total","TimeoutError")
  error._mirsa_stage={"--setup-info":"device-connection","--setup-secure-transfer":"session-handoff"}.get(args[1],"device-install")
  raise error from None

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
  transfer.send_prepared(binary,local,device_command)
 finally:
  if os.path.lexists(local):local.unlink()
 r.progress("وصل الظرف المشفّر. ارجع فوراً وافتح Mirsa Setup ليستورد البيانات قبل انتهاء مهلة الـ 10 دقائق من فتحه الأول. الاستيراد على الجهاز لسا مو مؤكّد، وما في إعادة تلقائية.")
def main(args):
 with step("startup","update-input","artifact-digest"):
  if args.setup_ipa_sha256.lower()!=EXPECTED_SETUP_SHA256:raise BoundaryError("Immutable reviewed Setup IPA required")
 ipa=artifact(args.setup_ipa,args.setup_ipa_sha256,args.setup_metadata)
 with step("startup","update-input","approval-check"):
  if re.fullmatch(r"approved-once-[A-Za-z0-9-]{4,100}",args.approved_attempt or "") is None:raise BoundaryError("One separately approved attempt required")
  if not sys.stdin.isatty():raise BoundaryError("Local interactive iSH required")
 with step("startup","signing-preflight","state-permissions"):
  private=Path.home()/".mirsa"/"signcheck";store=StateStore(private)
 binary=r.ROOT/"mirsa-test-install-i386"
 # Pins are local review/build output, never updated/downloaded by this route.
 with step("startup","dependency-preflight","payload-pins"):
  pins=json.loads((r.ROOT/"vendor-pins.json").read_text())
  for entry in pins["files"]:
   path=Path(entry["path"])
   if path.is_absolute() or ".." in path.parts:raise BoundaryError("Invalid payload pin")
   if hashlib.sha256((r.ROOT/path).read_bytes()).hexdigest()!=entry["sha256"]:raise BoundaryError("Vendored source hash mismatch")
 with step("startup","signing-preflight","state-permissions"),store.locked(),tempfile.TemporaryDirectory(prefix="setup-",dir=private) as work:
  work=Path(work);device_file=work/"device.plist"
  marker=private/"apple-login-attempted"
  with step("startup","signing-preflight","attempt-consumed"):
   if marker.exists():raise BoundaryError("Approved Apple attempt already consumed; no retry")
  with step("device-connection","device-snapshot-read","device-probe-failed"):
   device_command([str(binary),"--setup-info",str(device_file)])
  with step("device-metadata","device-identifier","device-metadata"):
   if device_file.is_symlink() or device_file.stat().st_size>65536:raise BoundaryError("Device metadata")
   device=plistlib.loads(device_file.read_bytes());udid=device.get("udid")
   if not isinstance(udid,str) or re.fullmatch(r"[0-9a-fA-F-]{20,64}",udid) is None:raise BoundaryError("Device identity")
  with step("anisette-client-info","dependency-preflight","attestation-failed"):
   server=r.select_anisette_server(servers())
   r.progress("External attestation service");r.progress(server)
   r.progress("This service sees your IP and device attestation, not password, token or verification code.")
   provider=r.NoResyncProvider(server,DirectoryKV(private/"anisette"/hashlib.sha256(server.encode()).hexdigest()))
   client=provider.get_client_info()
   gs=r.NoRetryGrandSlam(client_info=client.get("client_info",""),user_agent=client.get("user_agent",""))
   if not provider.state.is_provisioned():provider.provision(gs)
   provider.get_anisette_data()
  with step("credentials-prompt","update-input","credentials-refused"):
   email,password=r.credential_form();email=email.strip()
   if "@" not in email or len(email)>254 or not password:raise BoundaryError("Invalid credentials")
  # SAME irreversible one-attempt marker as the existing Mirsa flow. Never clear it.
  r.private_write(marker,b"One approved local sign-in attempt consumed. Do not retry without new approval.\n")
  account=AppleAccount(email,provider,gs)
  try:
   with step("apple-account-auth","auth-status","apple-auth-failed"):
    r.login_once(account,password)
   with step("apple-account-token","apptokens","apple-token-failed"):
    token=account.get_app_token()
   with step("developer-provisioning","developer-session","provisioning-failed"):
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
   with step("local-signing","signing-bundle","signing-failed"):
    signed,report=sign.sign_ipa(ipa,identity,{BUNDLE:profile},team.team_id,udid,work/"signed",progress=sign.SigningProgress(r.progress),setup_identity=True,setup_keychain_groups=device.get("setup_keychain_groups"))
    if report.get("bundle_id")!=BUNDLE:raise BoundaryError("Setup signed bundle mismatch")
    sign.verify_signed_ipa(signed,BUNDLE,identity,{BUNDLE:profile})
    snapshot=work/"verified-setup.plist"
    r.private_write(snapshot,plistlib.dumps(dict(udid=udid,artifact_sha256=hashlib.sha256(Path(signed).read_bytes()).hexdigest(),certificate_der=cert.cert_der,team=team.team_id,source_commit=SOURCE_COMMIT)))
   with step("device-install","signing-verify-outer","install-failed"):
    device_command([str(binary),"--install-setup-verified",str(signed),str(snapshot)])
   # EXACT same cert/key used to sign Setup, never retrieve/create a second identity.
   with step("session-handoff","signing-session-write","transfer-failed"):
    finish_transfer(signed,key,cert.cert_der,email,udid,binary,work)
  finally:
   password=None;account.drop()
class SafeParser(argparse.ArgumentParser):
 def error(self,message):
  # argparse's message/usage may contain user supplied arguments.
  raise ValueError("Invalid Setup arguments")
def parser():
 ap=SafeParser(description="Explicit approved Setup install only. No download/default artifact.")
 ap.add_argument("--setup-ipa",required=True);ap.add_argument("--setup-ipa-sha256",required=True)
 ap.add_argument("--setup-metadata",required=True);ap.add_argument("--approved-attempt",required=True)
 return ap
def cli(argv=None):
 try:
  with step("startup","update-input","invalid-arguments"):
   args=parser().parse_args(argv)
  main(args)
  return 0
 except SystemExit as exc:
  if exc.code==0:return 0
  report_failure(exc,"startup","update-input")
 except (Exception,KeyboardInterrupt) as exc:
  report_failure(exc)
 return 1
if __name__=="__main__":sys.exit(cli())
