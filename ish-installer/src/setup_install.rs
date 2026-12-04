use crate::Result;
use idevice::{provider::RsdProvider,services::rsd::RsdHandshake};
#[cfg(feature="readonly")]
pub async fn install(_: &RsdHandshake,_: &mut impl RsdProvider,_:&str,_:&str,_:&str)->Result<()>{
 Err("Setup install unavailable in readonly mode".into())
}
#[cfg(not(feature="readonly"))]
pub async fn install(rsd:&RsdHandshake,provider:&mut impl RsdProvider,udid:&str,ipa:&str,snapshot:&str)->Result<()>{
 use crate::install_protocol::failure;
 use std::os::unix::fs::{MetadataExt,OpenOptionsExt};
 use std::io::Read;
 let f=std::fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW|libc::O_NONBLOCK).open(snapshot)?;
 let m=f.metadata()?;
 if !m.is_file()||m.uid()!=unsafe{libc::getuid()}||m.mode()&0o777!=0o600||m.nlink()!=1||m.len()>65536{return Err(failure("setup-install-validate","LocalValidationError").into())}
 let mut b=vec![];f.take(65537).read_to_end(&mut b)?;
 let d:plist::Dictionary=plist::from_bytes(&b)?;
 if d.get("udid").and_then(plist::Value::as_string)!=Some(udid){return Err(failure("setup-install-validate","LocalValidationError").into())}
 let verifier=std::env::current_exe()?.parent().ok_or("missing helper parent")?.join("verify_setup_artifact.py");
 let mut command=std::process::Command::new("python3");command.arg("-I").arg(verifier).arg(ipa).arg(snapshot);
 crate::install_protocol::local_validation(command,180).await?;
 crate::test_install::install_setup_core(rsd,provider,ipa).await
}
pub async fn info(rsd:&RsdHandshake,provider:&mut impl RsdProvider,udid:&str,output:&str)->Result<()>{
 use idevice::{RsdService,installation_proxy::InstallationProxyClient};
 use crate::install_protocol::{failure,step};
 use std::{io::Write,os::unix::fs::OpenOptionsExt};
 let service=rsd.services.get("com.apple.mobile.installation_proxy.shim.remote").ok_or_else(||failure("setup-info","MissingService"))?;
 if service.port==0||service.uses_remote_xpc{return Err(failure("setup-info","UnsupportedService").into())}
 let stream=step("setup-info",provider.connect_to_service_port(service.port)).await?;
 let mut proxy=step("setup-info",<InstallationProxyClient as RsdService>::from_stream(stream)).await?;
 let apps=step("setup-info",proxy.get_apps(Some("Any"),Some(vec!["com.alaa.mirsa.setup".into()]))).await?;
 if apps.keys().any(|k|k!="com.alaa.mirsa.setup"){return Err(failure("setup-info","MalformedResponse").into())}
 let mut d=plist::Dictionary::new();d.insert("udid".into(),udid.into());
 if let Some(groups)=installed_setup_groups(apps.get("com.alaa.mirsa.setup"))? {
   d.insert("setup_keychain_groups".into(),plist::Value::Array(groups));
 }
 let mut b=vec![];plist::to_writer_xml(&mut b,&d)?;
 let mut f=std::fs::OpenOptions::new().write(true).create_new(true).custom_flags(libc::O_NOFOLLOW).mode(0o600).open(output)?;f.write_all(&b)?;f.sync_all()?;Ok(())
}


// Verified absence is distinct from an installed app with unreadable entitlements.
fn installed_setup_groups(app:Option<&plist::Value>)->Result<Option<Vec<plist::Value>>> {
 let Some(app)=app else {return Ok(None)};
 let groups=app.as_dictionary().and_then(|m|m.get("Entitlements"))
  .and_then(plist::Value::as_dictionary).and_then(|e|e.get("keychain-access-groups"))
  .and_then(plist::Value::as_array).ok_or_else(||crate::install_protocol::failure("setup-groups-unreadable","LocalValidationError"))?;
 if groups.is_empty() || groups.len()>32 || groups.iter().any(|v|v.as_string().is_none_or(|s|s.is_empty()||s.len()>255)) {
  return Err(crate::install_protocol::failure("setup-groups-malformed","LocalValidationError").into())
 }
 let mut seen=std::collections::HashSet::new();
 if groups.iter().any(|v|!seen.insert(v.as_string().unwrap())) {return Err(crate::install_protocol::failure("setup-groups-duplicate","LocalValidationError").into())}
 Ok(Some(groups.clone()))
}
#[cfg(test)] mod tests {
 use super::*;
 #[test] fn absent_is_not_unreadable() {
  assert!(installed_setup_groups(None).unwrap().is_none());
  assert!(installed_setup_groups(Some(&plist::Value::Dictionary(plist::Dictionary::new()))).is_err());
  assert!(installed_setup_groups(Some(&plist::Value::String("bad".into()))).is_err());
 }
 #[test] fn legacy_prefix_groups_retained_but_malformed_fails() {
  let make=|groups:Vec<plist::Value>|{
   let mut e=plist::Dictionary::new();e.insert("keychain-access-groups".into(),plist::Value::Array(groups));
   let mut a=plist::Dictionary::new();a.insert("Entitlements".into(),plist::Value::Dictionary(e));plist::Value::Dictionary(a)};
  let groups=vec![plist::Value::String("0123456789.com.alaa.mirsa.setup".into()),plist::Value::String("0123456789.shared".into())];
  assert_eq!(installed_setup_groups(Some(&make(groups.clone()))).unwrap(),Some(groups));
  for g in [vec![],vec![plist::Value::Integer(1.into())],vec!["duplicate".into(),"duplicate".into()]] {
   assert!(installed_setup_groups(Some(&make(g))).is_err());
  }
 }
}
