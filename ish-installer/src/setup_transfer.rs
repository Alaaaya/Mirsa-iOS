//! Setup-only secure transfer, separate from the existing redacted Mirsa handoff.
use crate::{Result, install_protocol::{failure,step}};
use idevice::{provider::RsdProvider, services::rsd::RsdHandshake};
use mirsa_setup_transfer::{Input, BUNDLE, DIRECTORY, MAX_CHALLENGE};
use zeroize::Zeroizing;
use std::{io::Read,os::unix::fs::{OpenOptionsExt,MetadataExt,PermissionsExt}};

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
 let now=std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_err(|_|failure("setup-clock","LocalValidationError"))?.as_secs();
 let encrypted=mirsa_setup_transfer::seal(&raw,&i,actual,now).map_err(|_|failure("setup-seal","LocalValidationError"))?;
 // Receiver replacement while sealing must not silently target a different challenge.
 let mut f=step("setup-challenge",afc.open(receiver,AfcFopenMode::RdOnly)).await?;
 let again=step("setup-challenge",f.read_n(MAX_CHALLENGE+1)).await?;step("setup-challenge",f.close()).await?;
 if raw!=again {return Err(failure("setup-challenge","LocalValidationError").into())}
 let temp=format!("{DIRECTORY}/.envelope-{:016x}.partial",rand::random::<u64>());
 let final_path=format!("{DIRECTORY}/envelope.json");
 let written:Result<()> = async {
 let mut f=step("setup-write",afc.open(temp.clone(),AfcFopenMode::WrOnly)).await?;
 step("setup-write",f.write_entire(&encrypted)).await?;step("setup-write",f.close()).await?;
 step("setup-publish",afc.rename(temp.clone(),final_path)).await?;Ok(())
 }.await;
 if written.is_err() {let _=tokio::time::timeout(std::time::Duration::from_secs(10),afc.remove(temp)).await;}
 written?;
 std::println!("MIRSA_SETUP_TRANSFER_V1 result=sealed receiver_import=unverified");
 // Existing protected signing identity remains on iSH for renewal.
 Ok(())
}
#[cfg(test)] mod tests {
 use super::*;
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
