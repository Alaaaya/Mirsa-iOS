//! Bounded fixed-vocabulary installation status reader. Never formats device errors.
use std::{fmt, future::Future, time::Duration};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
#[derive(Debug,Clone)]
pub struct InstallFailure { pub substage: &'static str, pub class: &'static str, pub protocol: &'static str, pub preflight: Option<PreflightDetail> }
#[derive(Debug,Clone)]
pub struct PreflightDetail { pub reason: &'static str, pub component: &'static str, pub team: &'static str }
pub fn preflight_failure(reason: &'static str, component: &'static str, team: &'static str)->InstallFailure {
 let mut e=failure("install-preflight","IsolationError");e.preflight=Some(PreflightDetail{reason,component,team});e
}
impl fmt::Display for InstallFailure { fn fmt(&self,f:&mut fmt::Formatter<'_>)->fmt::Result { write!(f,"standalone installation failed") } }
impl std::error::Error for InstallFailure {}
pub fn failure(stage: &'static str, class: &'static str)->InstallFailure {InstallFailure{substage:stage,class,protocol:"none",preflight:None}}
pub async fn step<T,E>(stage: &'static str, f: impl Future<Output=Result<T,E>>)->Result<T,InstallFailure> {
    match tokio::time::timeout(Duration::from_secs(45),f).await {Ok(Ok(v))=>Ok(v),Ok(Err(_))=>Err(failure(stage,"OperationError")),Err(_)=>Err(failure(stage,"TimeoutError"))}
}
/// Helper capability marker. Python scans the shipped binary for this exact
/// text instead of running an unknown flag on an older helper.
pub const CAPABILITIES: &str = "MIRSA_HELPER_CAPS_V1 progress afc-detail cleanup-warning handoff;";
/// Fixed AFC status names only (idevice AfcError codes). Never Display text.
pub fn afc_detail(e:&idevice::IdeviceError)->(i32,&'static str){
    use idevice::afc::errors::AfcError as A;
    match e {
        idevice::IdeviceError::Afc(a)=>(a.sub_code(),match a {
            A::Success=>"Success",A::UnknownError=>"UnknownError",A::OpHeaderInvalid=>"OpHeaderInvalid",A::NoResources=>"NoResources",
            A::ReadError=>"ReadError",A::WriteError=>"WriteError",A::UnknownPacketType=>"UnknownPacketType",A::InvalidArg=>"InvalidArg",
            A::ObjectNotFound=>"ObjectNotFound",A::ObjectIsDir=>"ObjectIsDir",A::PermDenied=>"PermDenied",A::ServiceNotConnected=>"ServiceNotConnected",
            A::OpTimeout=>"OpTimeout",A::TooMuchData=>"TooMuchData",A::EndOfData=>"EndOfData",A::OpNotSupported=>"OpNotSupported",
            A::ObjectExists=>"ObjectExists",A::ObjectBusy=>"ObjectBusy",A::NoSpaceLeft=>"NoSpaceLeft",A::OpWouldBlock=>"OpWouldBlock",
            A::IoError=>"IoError",A::OpInterrupted=>"OpInterrupted",A::OpInProgress=>"OpInProgress",A::InternalError=>"InternalError",
            A::MuxError=>"MuxError",A::NoMem=>"NoMem",A::NotEnoughData=>"NotEnoughData",A::DirNotEmpty=>"DirNotEmpty",
            A::UnknownOpcode=>"UnknownOpcode",A::InvalidMagic=>"InvalidMagic",A::MissingAttribute=>"MissingAttribute",#[allow(unreachable_patterns)] _=>"Unlisted"}),
        _=>(-1,"NotAfc"),
    }
}
/// Only our own random staging/handoff names may be printed; anything else is redacted.
pub fn safe_afc_path(path:&str)->&str{
    let ok=|prefix:&str,suffix:&str|path.strip_prefix(prefix).and_then(|r|r.strip_suffix(suffix)).is_some_and(|h|h.len()==16&&h.bytes().all(|c|c.is_ascii_digit()||(b'a'..=b'f').contains(&c)));
    if ok("PublicStaging/MirsaSigncheck-",".ipa")||ok(".mirsa-handoff-",".plist")||ok(".mirsa-handoff-",".partial") {path} else {"redacted"}
}
pub fn afc_line(stage:&'static str,path:&str,e:&idevice::IdeviceError)->String{
    let(code,name)=afc_detail(e);format!("MIRSA_AFC_V1 substage={stage} code={code} name={name} path={}",safe_afc_path(path))
}
/// Like `step`, but an AFC failure also emits one fixed MIRSA_AFC_V1 line.
pub async fn afc_step<T>(stage:&'static str,path:&str,f:impl Future<Output=Result<T,idevice::IdeviceError>>)->Result<T,InstallFailure>{
    match tokio::time::timeout(Duration::from_secs(45),f).await {
        Ok(Ok(v))=>Ok(v),
        Ok(Err(e))=>{std::eprintln!("{}",afc_line(stage,path,&e));Err(failure(stage,"OperationError"))},
        Err(_)=>Err(failure(stage,"TimeoutError")),
    }
}
/// One fixed progress line, flushed immediately (stdout may be a pipe).
pub fn progress(line:&str){use std::io::Write;let mut o=std::io::stdout().lock();let _=writeln!(o,"{line}");let _=o.flush();}
pub fn upload_line(done:usize,total:usize,chunk:usize,chunks:usize)->String{
    let pct=if total==0{100}else{(done as u128*100/total as u128) as usize};
    format!("MIRSA_PROGRESS_V1 phase=upload percent={pct} chunk={chunk}/{chunks} bytes={done}/{total}")
}
const INSTALL_STATUSES:[&str;17]=["CreatingStagingDirectory","ExtractingPackage","InspectingPackage","TakingInstallLock","PreflightingApplication","InstallingEmbeddedProfile","VerifyingApplication","CreatingContainer","InstallingApplication","PostflightingApplication","SandboxingApplication","GeneratingApplicationMap","UpdatingApplicationMap","CreatingPlaceholder","CopyingFiles","DownloadingApplication","Complete"];
pub fn install_line(status:&str,percent:Option<u64>)->String{
    let s=INSTALL_STATUSES.iter().copied().find(|x|*x==status).unwrap_or("Other");
    match percent {Some(p)=>format!("MIRSA_PROGRESS_V1 phase=install percent={p} status={s}"),None=>format!("MIRSA_PROGRESS_V1 phase=install status={s}")}
}
pub async fn local_validation(mut command:std::process::Command,seconds:u64)->Result<(),InstallFailure>{
    let mut child=command.stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).spawn().map_err(|_|failure("install-validate","LocalValidationError"))?;
    let deadline=tokio::time::Instant::now()+Duration::from_secs(seconds);
    loop {
        match child.try_wait(){
            Ok(Some(status))=>return if status.success(){Ok(())}else{Err(failure("install-validate","LocalValidationError"))},
            Ok(None)=>{},
            Err(_)=>{let _=child.kill();let _=child.wait();return Err(failure("install-validate","LocalValidationError"));}
        }
        if tokio::time::Instant::now()>=deadline {let _=child.kill();let _=child.wait();return Err(failure("install-validate","TimeoutError"));}
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}
fn io_failure(e: std::io::Error)->InstallFailure {failure("install-status",if e.kind()==std::io::ErrorKind::UnexpectedEof {"UnexpectedEOF"}else{"TransportError"})}
fn status(d: &plist::Dictionary)->Result<bool,InstallFailure> {
    if let Some(e)=d.get("Error") {
        let s=e.as_string().ok_or_else(||failure("install-status","MalformedResponse"))?;
        let safe=match s {"ApplicationVerificationFailed"=>"ApplicationVerificationFailed","PackageInspectionFailed"=>"PackageInspectionFailed","PackageExtractionFailed"=>"PackageExtractionFailed","ApplicationAlreadyInstalled"=>"ApplicationAlreadyInstalled","DeviceOSVersionTooLow"=>"DeviceOSVersionTooLow","DeviceFamilyNotSupported"=>"DeviceFamilyNotSupported","InstallProhibited"=>"InstallProhibited","MissingBundleIdentifier"=>"MissingBundleIdentifier","BundleVerificationFailed"=>"BundleVerificationFailed","InternalError"=>"InternalError",_=>"redacted"};
        return Err(InstallFailure{substage:"install-status",class:"DeviceInstallError",protocol:safe,preflight:None});
    }
    // Some services report description alone. Presence is a failure; never expose it.
    if d.contains_key("ErrorDescription") {return Err(InstallFailure{substage:"install-status",class:"DeviceInstallError",protocol:"redacted",preflight:None});}
    let s=d.get("Status").and_then(|v|v.as_string()).ok_or_else(||failure("install-status","MalformedResponse"))?;
    if s.is_empty() || s.len()>128 {return Err(failure("install-status","MalformedResponse"));}
    if let Some(p)=d.get("PercentComplete") {if p.as_unsigned_integer().is_none_or(|n|n>100) {return Err(failure("install-status","MalformedResponse"));}}
    let percent=d.get("PercentComplete").and_then(|p|p.as_unsigned_integer());
    progress(&install_line(s,percent));
    Ok(s=="Complete")
}
async fn frame<S:AsyncRead+Unpin+?Sized>(s:&mut S)->Result<plist::Dictionary,InstallFailure> {
    let n=s.read_u32().await.map_err(io_failure)? as usize;
    if n==0 || n>65536 {return Err(failure("install-status","ResponseLimit"));}
    let mut b=vec![0;n];s.read_exact(&mut b).await.map_err(io_failure)?;
    plist::from_bytes::<plist::Dictionary>(&b).map_err(|_|failure("install-status","MalformedResponse"))
}
async fn watch<S:AsyncRead+Unpin+?Sized>(s:&mut S, idle:Duration)->Result<(),InstallFailure> {
    for _ in 0..1024 {
        let d=tokio::time::timeout(idle,frame(s)).await.map_err(|_|failure("install-status","TimeoutError"))??;
        if status(&d)? {return Ok(());}
    }
    Err(failure("install-status","ResponseLimit"))
}
pub async fn install<S:AsyncRead+AsyncWrite+Unpin+?Sized>(s:&mut S,path:&str)->Result<(),InstallFailure> {
    let mut d=plist::Dictionary::new();d.insert("Command".into(),"Install".into());d.insert("PackagePath".into(),path.into());d.insert("ClientOptions".into(),plist::Value::Dictionary(plist::Dictionary::new()));
    let mut b=Vec::new();plist::to_writer_xml(&mut b,&d).map_err(|_|failure("install-request","LocalValidationError"))?;
    step("install-request",async {s.write_u32(b.len() as u32).await?;s.write_all(&b).await?;s.flush().await}).await?;
    tokio::time::timeout(Duration::from_secs(300),watch(s,Duration::from_secs(45))).await.map_err(|_|failure("install-status","TimeoutError"))?
}
#[cfg(test)] mod tests {
 use super::*;
 async fn send(s:&mut tokio::io::DuplexStream,d:plist::Dictionary){let mut b=vec![];plist::to_writer_xml(&mut b,&d).unwrap();s.write_u32(b.len() as u32).await.unwrap();s.write_all(&b).await.unwrap();}
 fn d(status:&str)->plist::Dictionary {let mut d=plist::Dictionary::new();d.insert("Status".into(),status.into());d}
 #[tokio::test] async fn partial_transport_placeholder_then_complete(){let(mut a,mut b)=tokio::io::duplex(7);let client=install(&mut a,"PublicStaging/MirsaSigncheck-synthetic.ipa");let server=async {let req=frame(&mut b).await.unwrap();assert_eq!(req["Command"].as_string(),Some("Install"));assert_eq!(req["PackagePath"].as_string(),Some("PublicStaging/MirsaSigncheck-synthetic.ipa"));for st in ["CreatingStagingDirectory","InstallingEmbeddedProfile","VerifyingApplication","CreatingPlaceholder","Complete"] {send(&mut b,d(st)).await;}};let(r,_)=tokio::join!(client,server);assert!(r.is_ok());}
 #[tokio::test] async fn placeholder_then_integrity_failure_preserves_only_symbol(){let(mut a,mut b)=tokio::io::duplex(8192);let server=async {send(&mut b,d("CreatingPlaceholder")).await;let mut x=d("Complete");x.insert("Error".into(),"ApplicationVerificationFailed".into());x.insert("ErrorDescription".into(),"private account path UDID token".into());send(&mut b,x).await;};let(r,_)=tokio::join!(watch(&mut a,Duration::from_secs(1)),server);let e=r.unwrap_err();assert_eq!(e.protocol,"ApplicationVerificationFailed");assert_eq!(e.class,"DeviceInstallError");assert!(!format!("{e:?}").contains("private"));}
 #[tokio::test] async fn eof_without_complete_not_success(){let(mut a,mut b)=tokio::io::duplex(8192);let server=async {send(&mut b,d("CreatingPlaceholder")).await;drop(b);};let(r,_)=tokio::join!(watch(&mut a,Duration::from_secs(1)),server);assert_eq!(r.unwrap_err().class,"UnexpectedEOF");}
 #[tokio::test] async fn bounded_idle_and_slow_progress(){let(mut a,mut b)=tokio::io::duplex(8192);let server=async {for _ in 0..3 {tokio::time::sleep(Duration::from_millis(3)).await;send(&mut b,d("Installing")).await;}send(&mut b,d("Complete")).await;};let(r,_)=tokio::join!(watch(&mut a,Duration::from_millis(30)),server);assert!(r.is_ok());let(_peer,mut a)=tokio::io::duplex(8);assert_eq!(watch(&mut a,Duration::from_millis(1)).await.unwrap_err().class,"TimeoutError");}
 #[test] fn malformed_and_error_privacy(){for st in ["",&"x".repeat(129)] {assert!(status(&d(st)).is_err());}for e in ["secret/identifier","ApplicationVerificationFailed\nprivate"] {let mut x=d("Complete");x.insert("Error".into(),e.into());assert_eq!(status(&x).unwrap_err().protocol,"redacted");}let mut x=d("Installing");x.insert("PercentComplete".into(),101u64.into());assert!(status(&x).is_err());assert!(status(&plist::Dictionary::new()).is_err());}
 #[tokio::test] async fn malformed_and_oversize_frames(){for bytes in [vec![0,0,0,0],vec![0,1,0,1],vec![0,0,0,3,1,2,3]] {let(mut a,mut b)=tokio::io::duplex(64);b.write_all(&bytes).await.unwrap();assert!(frame(&mut a).await.is_err());}}
 #[tokio::test] async fn response_count_bounded(){let(mut a,mut b)=tokio::io::duplex(4096);let server=async {for _ in 0..1024 {send(&mut b,d("Installing")).await;}};let(r,_)=tokio::join!(watch(&mut a,Duration::from_secs(1)),server);assert_eq!(r.unwrap_err().class,"ResponseLimit");}
}
#[cfg(all(test,not(feature="readonly")))] mod afc_tests {
 use super::*;
 use idevice::{Idevice,afc::{AfcClient,MAGIC,opcode::{AfcOpcode,AfcFopenMode},packet::{AfcPacket,AfcPacketHeader}}};
 async fn reply(s:&mut Idevice,n:u64,op:AfcOpcode,value:u64){let b=value.to_le_bytes().to_vec();s.send_raw(&AfcPacket{header:AfcPacketHeader{magic:MAGIC,entire_len:48,header_payload_len:48,packet_num:n,operation:op},header_payload:b,payload:vec![]}.serialize()).await.unwrap();}
 async fn upload(bytes:Vec<u8>,fail_close:bool)->Result<(),InstallFailure> {
  let(a,b)=tokio::io::duplex(257);let mut afc=AfcClient::new(Idevice::new(Box::new(a),"synthetic"));let mut server=Idevice::new(Box::new(b),"synthetic");
  let expected=bytes.clone();let client=async {let mut f=step("afc-open",afc.open("PublicStaging/synthetic.ipa",AfcFopenMode::WrOnly)).await?;for c in bytes.chunks(32768){step("afc-write",f.write_entire(c)).await?;}step("afc-close",f.close()).await};
  let service=async {let p=AfcPacket::read(&mut server).await.unwrap();assert_eq!(p.header.operation,AfcOpcode::FileOpen);reply(&mut server,p.header.packet_num,AfcOpcode::FileOpenRes,1).await;let mut received=vec![];loop{let p=AfcPacket::read(&mut server).await.unwrap();if p.header.operation==AfcOpcode::FileClose {assert_eq!(received,expected);reply(&mut server,p.header.packet_num,AfcOpcode::Status,if fail_close {20}else{0}).await;break;}assert_eq!(p.header.operation,AfcOpcode::Write);assert!(p.payload.len()<=32768);received.extend(p.payload);reply(&mut server,p.header.packet_num,AfcOpcode::Status,0).await;}};
  let(r,_)=tokio::join!(client,service);r
 }
 #[tokio::test] async fn chunk_boundaries_and_large_partial_writes(){for n in [1,32767,32768,32769,1024*1024+1]{let bytes=(0..n).map(|n|(n%251)as u8).collect();upload(bytes,false).await.unwrap();}}
 #[tokio::test] async fn close_failure_is_not_success(){let e=upload(vec![1;32769],true).await.unwrap_err();assert_eq!(e.substage,"afc-close");}
 #[tokio::test] async fn malformed_afc_lengths_fail_before_allocating(){for(entire,header)in [(39,39),(48,49),(u64::MAX,40)]{let(a,b)=tokio::io::duplex(64);let mut s=Idevice::new(Box::new(b),"synthetic");let mut c=Idevice::new(Box::new(a),"synthetic");s.send_raw(&AfcPacketHeader{magic:MAGIC,entire_len:entire,header_payload_len:header,packet_num:0,operation:AfcOpcode::Status}.serialize()).await.unwrap();assert!(AfcPacket::read(&mut c).await.is_err());}}
}
pub async fn lookup<S:AsyncRead+AsyncWrite+Unpin+?Sized>(s:&mut S,ids:&[String])->Result<plist::Dictionary,InstallFailure> {
 let mut opts=plist::Dictionary::new();opts.insert("ApplicationType".into(),"User".into());opts.insert("BundleIDs".into(),plist::Value::Array(ids.iter().cloned().map(plist::Value::String).collect()));
 let mut d=plist::Dictionary::new();d.insert("Command".into(),"Lookup".into());d.insert("ClientOptions".into(),opts.into());
 let mut b=vec![];plist::to_writer_xml(&mut b,&d).map_err(|_|failure("install-preflight","MalformedResponse"))?;
 step("install-preflight",async {s.write_u32(b.len() as u32).await?;s.write_all(&b).await?;s.flush().await}).await?;
 let d=step("install-preflight",frame(s)).await?;
 if d.contains_key("Error")||d.contains_key("ErrorDescription"){return Err(failure("install-preflight","OperationError"));}
 let apps=d.get("LookupResult").and_then(plist::Value::as_dictionary).ok_or_else(||failure("install-preflight","MalformedResponse"))?;
 if apps.keys().any(|k|!ids.contains(k)){return Err(failure("install-preflight","IsolationError"));}Ok(apps.clone())
}
#[cfg(test)] mod local_tests {
 use super::*;
 #[tokio::test]async fn native_child_exit_and_timeout_are_bounded(){
  let mut ok=std::process::Command::new("sh");ok.arg("-c").arg("exit 0");assert!(local_validation(ok,1).await.is_ok());
  let mut bad=std::process::Command::new("sh");bad.arg("-c").arg("exit 7");assert_eq!(local_validation(bad,1).await.unwrap_err().class,"LocalValidationError");
  let mut slow=std::process::Command::new("sleep");slow.arg("2");assert_eq!(local_validation(slow,0).await.unwrap_err().class,"TimeoutError");
 }
}
// An unfiltered Lookup is a single bounded response, not a paginated Browse.
pub fn catalog_response(d:&plist::Dictionary)->Result<plist::Dictionary,InstallFailure>{
 let bad=||failure("install-preflight","MalformedResponse");
 if d.contains_key("Error")||d.contains_key("ErrorDescription"){return Err(failure("install-preflight","OperationError"));}
 if d.get("Status").is_some_and(|s|s.as_string()!=Some("Complete")) || ["CurrentList","CurrentIndex","CurrentAmount","Total"].iter().any(|k|d.contains_key(*k)){return Err(bad());}
 let all=d.get("LookupResult").and_then(plist::Value::as_dictionary).ok_or_else(bad)?;
 if all.len()>8192{return Err(failure("install-preflight","ResponseLimit"));}
 let mut chosen=plist::Dictionary::new();let mut unknown=false;
 // Validate every entry before discarding unrelated metadata. Never interpret a
 // malformed/partial catalog as evidence of absence.
 for (id,v) in all{
  if id.is_empty() || id.len()>255 || !id.bytes().all(|b|b.is_ascii_alphanumeric()||b"._-".contains(&b)){return Err(bad());}
  let m=v.as_dictionary().ok_or_else(bad)?;
  if !crate::mirsa_update::candidate(id) && m.get("CFBundleIdentifier").and_then(plist::Value::as_string)!=Some(id){return Err(bad());}
  if crate::mirsa_update::candidate(id){chosen.insert(id.clone(),v.clone());}
  else if id.starts_with(&format!("{}.",crate::mirsa_update::BASE)) && !crate::mirsa_update::known_namespace_exclusion(id){
   unknown=true;
  }
 }
 if unknown{if chosen.is_empty(){return Err(preflight_failure("unknown-namespace","catalog","unavailable"));}std::eprintln!("MIRSA_PREFLIGHT_WARN_V1 reason=identity-policy-relaxed component=main team=unavailable");}
 if !chosen.is_empty(){crate::mirsa_update::validate(&chosen).map_err(|e|e.downcast_ref::<InstallFailure>().cloned().unwrap_or_else(||preflight_failure("validation-internal","catalog","unavailable")))?;}
 Ok(chosen)
}
pub async fn lookup_catalog<S:AsyncRead+AsyncWrite+Unpin+?Sized>(s:&mut S)->Result<plist::Dictionary,InstallFailure>{
 let mut opts=plist::Dictionary::new();opts.insert("ApplicationType".into(),"User".into());
 let mut d=plist::Dictionary::new();d.insert("Command".into(),"Lookup".into());d.insert("ClientOptions".into(),opts.into());
 let mut b=vec![];plist::to_writer_xml(&mut b,&d).map_err(|_|failure("install-preflight","MalformedResponse"))?;
 let read=async{
  s.write_u32(b.len()as u32).await.map_err(io_failure)?;s.write_all(&b).await.map_err(io_failure)?;s.flush().await.map_err(io_failure)?;
  let n=s.read_u32().await.map_err(io_failure)? as usize;
  if n==0 || n>16*1024*1024{return Err(failure("install-preflight","ResponseLimit"));}
  let mut b=vec![0;n];s.read_exact(&mut b).await.map_err(io_failure)?;
  let d:plist::Dictionary=plist::from_bytes(&b).map_err(|_|failure("install-preflight","MalformedResponse"))?;
  catalog_response(&d)
 };
 tokio::time::timeout(Duration::from_secs(45),read).await.map_err(|_|failure("install-preflight","TimeoutError"))?
}
#[cfg(test)] mod stage_tests {
 use super::*;
 #[test] fn fixed_progress_lines(){
  assert_eq!(upload_line(0,10,0,1),"MIRSA_PROGRESS_V1 phase=upload percent=0 chunk=0/1 bytes=0/10");
  assert_eq!(upload_line(10,10,1,1),"MIRSA_PROGRESS_V1 phase=upload percent=100 chunk=1/1 bytes=10/10");
  assert_eq!(install_line("VerifyingApplication",Some(40)),"MIRSA_PROGRESS_V1 phase=install percent=40 status=VerifyingApplication");
  assert_eq!(install_line("/private/var/secret",None),"MIRSA_PROGRESS_V1 phase=install status=Other");
 }
 #[test] fn afc_detail_names_and_path_privacy(){
  let e=idevice::IdeviceError::Afc(idevice::afc::errors::AfcError::ObjectNotFound);
  assert_eq!(afc_detail(&e),(8,"ObjectNotFound"));
  assert_eq!(afc_line("afc-cleanup","PublicStaging/MirsaSigncheck-0123456789abcdef.ipa",&e),"MIRSA_AFC_V1 substage=afc-cleanup code=8 name=ObjectNotFound path=PublicStaging/MirsaSigncheck-0123456789abcdef.ipa");
  assert_eq!(safe_afc_path("PublicStaging/../../etc"),"redacted");
  assert_eq!(safe_afc_path("PublicStaging/MirsaSigncheck-0123456789ABCDEF.ipa"),"redacted");
  assert_eq!(afc_detail(&idevice::IdeviceError::UnexpectedResponse("private".into())),(-1,"NotAfc"));
 }
 #[test] fn capabilities_marker_text(){assert!(CAPABILITIES.starts_with("MIRSA_HELPER_CAPS_V1 ")&&CAPABILITIES.contains(" handoff"));}
}
