//! Setup-only secure transfer, separate from the existing redacted Mirsa handoff.
use crate::{Result, install_protocol::{failure,step}};
use idevice::{provider::RsdProvider, services::rsd::RsdHandshake};
use mirsa_setup_transfer::{Input, BUNDLE, DIRECTORY, MAX_CHALLENGE};
use zeroize::Zeroizing;
use std::{io::Read,os::unix::fs::{OpenOptionsExt,MetadataExt,PermissionsExt}};

use std::time::{Duration,Instant,SystemTime,UNIX_EPOCH};
const IMPORT_RESERVE:Duration=Duration::from_secs(30);
const PUBLICATION_BUDGET:Duration=Duration::from_secs(45);
struct TransferDeadline { wall:Duration, mono:Instant, expires:Duration }
impl TransferDeadline {
 fn new(expires:u64,wall:Duration)->Result<Self>{
  let d=Self{wall,mono:Instant::now(),expires:Duration::from_secs(expires)};
  d.remaining(wall,Duration::ZERO)?;Ok(d)
 }
 fn remaining(&self,wall:Duration,elapsed:Duration)->Result<Duration>{
  let expected=self.wall.checked_add(elapsed).ok_or_else(||failure("setup-clock","LocalValidationError"))?;
  // Clock sampling jitter is tolerated only within 250ms; detected steps in either
  // direction fail closed. The independent monotonic cap can never be extended.
  if wall.abs_diff(expected)>Duration::from_millis(250) {
   return Err(failure("setup-clock","LocalValidationError").into())
  }
  let latest=wall.max(expected);
  let left=self.expires.checked_sub(latest).and_then(|v|v.checked_sub(IMPORT_RESERVE))
   .filter(|v|!v.is_zero()).ok_or_else(||failure("setup-deadline","TimeoutError"))?;
  Ok(left.min(PUBLICATION_BUDGET))
 }
 fn check(&self)->Result<Duration>{self.remaining(wall_now()?,self.mono.elapsed())}
}
fn wall_now()->Result<Duration>{
 SystemTime::now().duration_since(UNIX_EPOCH).map_err(|_|failure("setup-clock","LocalValidationError").into())
}
async fn bounded_publication(budget:Duration,f:impl std::future::Future<Output=Result<()>>)->Result<()>{
 tokio::time::timeout(budget,f).await.map_err(|_|failure("setup-deadline","TimeoutError"))?
}
async fn cleanup_failed(result:Result<()>,cleanup:impl std::future::Future<Output=()>)->Result<()> {
 if result.is_err(){let _=tokio::time::timeout(Duration::from_secs(10),cleanup).await;}
 result
}

fn input(path:&str)->Result<Input> {
 let f=std::fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW|libc::O_NONBLOCK).open(path)
 .map_err(|_|failure("setup-input","LocalValidationError"))?;
 let m=f.metadata().map_err(|_|failure("setup-input","LocalValidationError"))?;
 if !m.is_file() || m.nlink()!=1 || m.uid()!=unsafe{libc::getuid()} || m.permissions().mode()&0o777!=0o600 || m.len()>2*1024*1024 {
 return Err(failure("setup-input","LocalValidationError").into()) }
 let mut bytes=Zeroizing::new(Vec::new());f.take(2*1024*1024+1).read_to_end(&mut bytes).map_err(|_|failure("setup-input","LocalValidationError"))?;
 serde_json::from_slice(&bytes).map_err(|_|failure("setup-input","LocalValidationError").into())
}
pub fn vend_ok(reply:&plist::Dictionary)->bool {
 !reply.contains_key("Error") && reply.get("Status").and_then(plist::Value::as_string)==Some("Complete")
}
#[cfg(feature="readonly")]
pub async fn write(_: &RsdHandshake,_: &mut impl RsdProvider,_:&str,_:&str,_:&std::path::Path)->Result<()> {
 Err(failure("setup-readonly","UnsupportedService").into())
}
#[cfg(not(feature="readonly"))]
pub async fn write(rsd:&RsdHandshake,provider:&mut impl RsdProvider,actual:&str,path:&str,pairing_dir:&std::path::Path)->Result<()> {
 use idevice::{RsdService,house_arrest::HouseArrestClient,afc::{AfcClient,opcode::AfcFopenMode}};
 use base64::Engine;
 let i=input(path)?;
 // Bind provided pairing to the very same protected record that authenticated this tunnel.
 let supplied=Zeroizing::new(base64::engine::general_purpose::STANDARD.decode(&i.pairing_plist).map_err(|_|failure("setup-input","LocalValidationError"))?);
 let current=Zeroizing::new(crate::record_store::snapshot(pairing_dir).map_err(|_|failure("setup-input","LocalValidationError"))?);
 if *supplied!=*current || idevice::remote_pairing::RpPairingFile::from_bytes(&supplied).is_err() {
 return Err(failure("setup-pairing","LocalValidationError").into()) }
 let s=rsd.services.get("com.apple.mobile.house_arrest.shim.remote").ok_or_else(||failure("setup-connect","MissingService"))?;
 if s.port==0 || s.uses_remote_xpc {return Err(failure("setup-connect","UnsupportedService").into())}
 let stream=step("setup-connect",provider.connect_to_service_port(s.port)).await?;
 let mut client=step("setup-connect",<HouseArrestClient as RsdService>::from_stream(stream)).await?;
 let mut req=plist::Dictionary::new();req.insert("Command".into(),"VendContainer".into());req.insert("Identifier".into(),BUNDLE.into());
 // Deliberately bypass vend_container's permissive response handling. Exact scoped request,
 // bounded plist framing and explicit Complete status before constructing AFC.
 use tokio::io::{AsyncReadExt,AsyncWriteExt};
 let mut request=Vec::new();plist::to_writer_xml(&mut request,&req).map_err(|_|failure("setup-vend","LocalValidationError"))?;
 let socket=idevice::IdeviceService::get_socket(&mut client).ok_or_else(||failure("setup-vend","TransportError"))?;
 let reply=step("setup-vend",async {
     socket.write_all(&(request.len() as u32).to_be_bytes()).await?;
     socket.write_all(&request).await?;socket.flush().await?;
     let n=socket.read_u32().await? as usize;
     if n==0 || n>8192 {return Err(std::io::Error::other("invalid HouseArrest response"))}
     let mut bytes=vec![0;n];socket.read_exact(&mut bytes).await?;
     plist::from_bytes::<plist::Dictionary>(&bytes).map_err(|_|std::io::Error::other("invalid HouseArrest response"))
 }).await?;
 if !vend_ok(&reply) {return Err(failure("setup-vend","UnsupportedService").into())}
 let mut afc=AfcClient::new(client.idevice);
 let receiver=format!("{DIRECTORY}/receiver.json");
 // Setup must have been opened once. Never create a receiver or fall back to Documents.
 let meta=match step("setup-open-once",afc.get_file_info(&receiver)).await {
 Ok(m)=>m,Err(e)=>{std::eprintln!("افتح Mirsa Setup مرة، وبعدها ارجع واطلب النقل. ما رح أعيد المحاولة تلقائياً.");return Err(e.into())}
 };
 if meta.size==0 || meta.size>MAX_CHALLENGE || meta.st_ifmt!="S_IFREG" || meta.st_link_target.is_some() {return Err(failure("setup-challenge","LocalValidationError").into())}
 let mut f=step("setup-challenge",afc.open(receiver.clone(),AfcFopenMode::RdOnly)).await?;
 let raw=step("setup-challenge",f.read_n(MAX_CHALLENGE+1)).await?;
 step("setup-challenge",f.close()).await?;
 let wall=wall_now()?;
 let challenge=mirsa_setup_transfer::validate(&raw,&i,actual,wall.as_secs()).map_err(|_|failure("setup-challenge","LocalValidationError"))?;
 let deadline=TransferDeadline::new(challenge.expires_at,wall)?;
 let budget=deadline.check()?;
 let temp=format!("{DIRECTORY}/.envelope-{:016x}.partial",rand::random::<u64>());
 let final_path=format!("{DIRECTORY}/envelope.json");
 let written=bounded_publication(budget,async {
 let encrypted=mirsa_setup_transfer::seal(&raw,&i,actual,wall.as_secs()).map_err(|_|failure("setup-seal","LocalValidationError"))?;
 // Receiver replacement while sealing must not silently target a different challenge.
 let mut f=step("setup-challenge",afc.open(receiver,AfcFopenMode::RdOnly)).await?;
 let again=step("setup-challenge",f.read_n(MAX_CHALLENGE+1)).await?;step("setup-challenge",f.close()).await?;
 if raw!=again {return Err(failure("setup-challenge","LocalValidationError").into())}
 let mut f=step("setup-write",afc.open(temp.clone(),AfcFopenMode::WrOnly)).await?;
 step("setup-write",f.write_entire(&encrypted)).await?;step("setup-write",f.close()).await?;
 deadline.check()?;
 step("setup-publish",afc.rename(temp.clone(),final_path)).await?;Ok(())
 }).await;
 cleanup_failed(written,async {let _=afc.remove(temp).await;}).await?;
 std::println!("MIRSA_SETUP_TRANSFER_V1 result=sealed receiver_import=unverified");
 // Existing protected signing identity remains on iSH for renewal.
 Ok(())
}
#[cfg(test)] mod tests {
 use super::*;
 #[test] fn deadline_reserves_import_time_and_caps_existing_budget() {
  let wall=Duration::from_secs(1000);
  for expiry in [999,1000,1029,1030] {assert!(TransferDeadline::new(expiry,wall).is_err())}
  let near=TransferDeadline::new(1031,wall).unwrap();
  assert_eq!(near.remaining(wall,Duration::ZERO).unwrap(),Duration::from_secs(1));
  let d=TransferDeadline::new(1600,wall).unwrap();
  assert_eq!(d.remaining(wall,Duration::ZERO).unwrap(),PUBLICATION_BUDGET);
  assert!(d.remaining(Duration::from_secs(1570),Duration::from_secs(570)).is_err());
  assert_eq!(d.remaining(Duration::from_secs(1569),Duration::from_secs(569)).unwrap(),Duration::from_secs(1));
 }
 #[test] fn wall_clock_steps_fail_closed_without_extending_monotonic_window() {
  let d=TransferDeadline::new(1600,Duration::from_secs(1000)).unwrap();
  assert!(d.remaining(Duration::from_secs(999),Duration::ZERO).is_err());
  assert!(d.remaining(Duration::from_secs(1001),Duration::ZERO).is_err());
  assert!(d.remaining(Duration::from_secs(1000),Duration::from_secs(1)).is_err());
  assert!(d.remaining(Duration::from_secs(1601),Duration::from_secs(601)).is_err());
 }
 #[tokio::test] async fn publication_timeout_cancels_and_cleans_partial() {
  use std::sync::{Arc,atomic::{AtomicBool,Ordering}};
  struct Cancelled(Arc<AtomicBool>);
  impl Drop for Cancelled {fn drop(&mut self){self.0.store(true,Ordering::SeqCst);}}
  let cancelled=Arc::new(AtomicBool::new(false));
  let cleaned=AtomicBool::new(false);
  let c=cancelled.clone();
  let result=bounded_publication(Duration::from_millis(1),async move{
   let _guard=Cancelled(c);std::future::pending::<Result<()>>().await
  }).await;
  assert!(cleanup_failed(result,async{cleaned.store(true,Ordering::SeqCst)}).await.is_err());
  assert!(cancelled.load(Ordering::SeqCst));assert!(cleaned.load(Ordering::SeqCst));
  cleaned.store(false,Ordering::SeqCst);
  cleanup_failed(Ok(()),async{cleaned.store(true,Ordering::SeqCst)}).await.unwrap();
  assert!(!cleaned.load(Ordering::SeqCst));
 }
 #[test] fn vend_error_and_missing_status_fail_closed() {
 let mut d=plist::Dictionary::new();assert!(!vend_ok(&d));
 d.insert("Status".into(),"Complete".into());assert!(vend_ok(&d));
 d.insert("Error".into(),"Denied".into());assert!(!vend_ok(&d));
 d.insert("Error".into(),plist::Value::Integer(1.into()));assert!(!vend_ok(&d));
 }
 #[test] fn unsafe_input_and_unknown_fields_fail() {
 assert!(input("/dev/null").is_err());
 let p=std::env::temp_dir().join(format!("setup-input-{:016x}",rand::random::<u64>()));
 std::fs::write(&p,b"{}").unwrap();assert!(input(p.to_str().unwrap()).is_err());std::fs::remove_file(p).unwrap();
 }
}
