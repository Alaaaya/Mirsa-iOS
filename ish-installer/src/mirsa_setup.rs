//! Setup has a separate catalog and never selects the full Mirsa application.
use crate::{Result,install_protocol::{failure,step}};
use idevice::{provider::RsdProvider,services::rsd::RsdHandshake};
pub const BASE:&str="com.alaa.mirsa.setup";
pub fn candidate(id:&str)->bool{id==BASE || id.strip_prefix(&format!("{BASE}.")).is_some_and(crate::mirsa_update::team_valid)}
pub fn validate(apps:&plist::Dictionary)->Result<String>{
 if apps.len()!=1{return Err(failure("setup-preflight","IsolationError").into());}
 let (id,v)=apps.iter().next().unwrap();
 if !candidate(id) || v.as_dictionary().is_none(){return Err(failure("setup-preflight","MalformedResponse").into());}Ok(id.clone())
}
pub fn select_any(state:&plist::Dictionary,apps:&plist::Dictionary)->Result<String>{
 if state.get("target_kind").and_then(plist::Value::as_string)!=Some("setup"){return crate::mirsa_update::select_target(state,apps);}
 if !apps.is_empty(){return validate(apps);}
 if state.get("catalog_complete").and_then(plist::Value::as_boolean)!=Some(true){return Err(failure("setup-preflight","MalformedResponse").into());}
 let team=state.get("selected_team").and_then(plist::Value::as_string).filter(|s|crate::mirsa_update::team_valid(s)).ok_or_else(||failure("setup-preflight","LocalValidationError"))?;
 Ok(format!("{BASE}.{team}"))
}
pub fn snapshot_bytes(apps:&plist::Dictionary,udid:&str)->Result<Vec<u8>>{
 let mut compact=plist::Dictionary::new();
 if !apps.is_empty(){let id=validate(apps)?;let m=apps[&id].as_dictionary().unwrap();let mut main=crate::mirsa_update::compact_component(m);
 // The artifact verifier derives extension identifiers from the actual IPA.
 if let Some(p)=m.get("PlugIns").and_then(plist::Value::as_dictionary){let mut hints=plist::Dictionary::new();for(k,v)in p{if let Some(m)=v.as_dictionary(){hints.insert(k.clone(),crate::mirsa_update::compact_component(m).into());}}main.insert("PlugIns".into(),hints.into());}
 compact.insert(id,main.into());}
 let mut d=plist::Dictionary::new();d.insert("target_kind".into(),"setup".into());d.insert("udid".into(),udid.into());d.insert("apps".into(),compact.into());d.insert("catalog_complete".into(),true.into());
 let mut b=vec![];plist::to_writer_xml(&mut b,&d).map_err(|_|failure("setup-preflight","LocalValidationError"))?;if b.len()>65536{return Err(failure("setup-preflight","ResponseLimit").into());}Ok(b)
}
pub async fn preflight(rsd:&RsdHandshake,p:&mut impl RsdProvider,udid:&str,out:&str)->Result<()>{
 use std::{fs::OpenOptions,io::Write,os::unix::fs::OpenOptionsExt};
 let apps=crate::mirsa_update::lookup_target(rsd,p,true).await?;
 let bytes=snapshot_bytes(&apps,udid)?;let mut f=OpenOptions::new().write(true).create_new(true).mode(0o600).custom_flags(libc::O_NOFOLLOW).open(out).map_err(|_|failure("setup-preflight","LocalValidationError"))?;f.write_all(&bytes)?;f.sync_all()?;Ok(())
}
fn private_plist(path:&std::path::Path)->Result<plist::Dictionary>{
 use std::{fs::OpenOptions,io::Read,os::unix::fs::{MetadataExt,OpenOptionsExt,PermissionsExt}};
 let bad=||failure("setup-handoff","LocalValidationError");
 let f=OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW|libc::O_NONBLOCK).open(path).map_err(|_|bad())?;let m=f.metadata().map_err(|_|bad())?;
 if !m.is_file()||m.nlink()!=1||m.uid()!=unsafe{libc::getuid()}||m.permissions().mode()&0o077!=0||m.len()>1024*1024{return Err(bad().into());}
 let mut b=vec![];f.take(1024*1024+1).read_to_end(&mut b).map_err(|_|bad())?;if b.len()>1024*1024{return Err(bad().into());}plist::from_bytes(&b).map_err(|_|bad().into())
}
pub fn validate_session(d:&plist::Dictionary,bundle:&str,now:u64)->Result<()>{
 let bad=||failure("setup-handoff","LocalValidationError");
 let created=d.get("created_at").and_then(plist::Value::as_unsigned_integer).ok_or_else(bad)?;let expiry=d.get("expires_at").and_then(plist::Value::as_unsigned_integer).ok_or_else(bad)?;
 if d.get("schema").and_then(plist::Value::as_unsigned_integer)!=Some(1)||d.get("recipient_bundle").and_then(plist::Value::as_string)!=Some(bundle)||created>now||expiry<=now||expiry<=created||expiry-created>3600{return Err(bad().into());}
 if d.keys().any(|k| !["schema","recipient_bundle","created_at","expires_at","apple_session"].contains(&k.as_str())){return Err(bad().into());}
 let a=d.get("apple_session").and_then(plist::Value::as_dictionary).ok_or_else(bad)?;
 if a.len()!=5 || !["email","spd","token","team","certificate"].iter().all(|k|a.contains_key(*k)){return Err(bad().into());}Ok(())
}
pub async fn install(rsd:&RsdHandshake,p:&mut impl RsdProvider,udid:&str,ipa:&str,snapshot:&str,session:&str,dir:&std::path::Path)->Result<()>{
 let state=private_plist(std::path::Path::new(snapshot))?;
 if state.get("target_kind").and_then(plist::Value::as_string)!=Some("setup")||state.get("udid").and_then(plist::Value::as_string)!=Some(udid){return Err(failure("setup-preflight","IsolationError").into());}
 let apps=crate::mirsa_update::lookup_target(rsd,p,true).await?;let id=select_any(&state,&apps)?;
 let mut handoff=private_plist(std::path::Path::new(session))?;
 let now=std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_secs();validate_session(&handoff,&id,now)?;
 let pairing:plist::Dictionary=plist::from_bytes(&crate::record_store::snapshot(dir)?).map_err(|_|failure("setup-handoff","LocalValidationError"))?;
 handoff.insert("pairing_record".into(),pairing.into());
 crate::test_install::install_core(rsd,p,ipa,&id,Some(&apps),Some(snapshot)).await?;
 // Existing install_core confirms this exact bundle before returning success.
 handoff_to_documents(rsd,p,&id,&handoff).await
}
async fn handoff_to_documents(rsd:&RsdHandshake,p:&mut impl RsdProvider,bundle:&str,_handoff:&plist::Dictionary)->Result<()>{
 use idevice::{RsdService,house_arrest::HouseArrestClient};
 let transfer:Result<()>=async{
 let service=rsd.services.get("com.apple.mobile.house_arrest.shim.remote").ok_or_else(||failure("setup-handoff","MissingService"))?;
 if service.port==0||service.uses_remote_xpc{return Err(failure("setup-handoff","UnsupportedService").into());}
 let stream=step("setup-handoff-connect",p.connect_to_service_port(service.port)).await?;
 let house=step("setup-handoff-checkin",HouseArrestClient::from_stream(stream)).await?;
 let _afc=step("setup-handoff-documents",house.vend_documents(bundle)).await?;
 // The vendored AFC API exposes no chmod/set_file_info operation. Do not
 // upload session secrets without the required 0600 permission guarantee.
 Err(failure("setup-handoff-permissions","UnsupportedService").into())
 }.await;
 if transfer.is_err(){std::eprintln!("MIRSA_SETUP_HANDOFF_V1 status=failed reason=private-file-transfer-unavailable");std::println!("MIRSA_SETUP_INSTALL_V1 status=installed-only handoff=unavailable");}Ok(())
}
#[cfg(test)]mod tests{
 use super::*;
 #[test]fn setup_namespace(){for s in [BASE,"com.alaa.mirsa.setup.a123456789"]{assert!(candidate(s));assert!(crate::test_install::allowed(s));}for s in ["com.alaa.mirsa","com.alaa.mirsa.setup.bad","com.alaa.mirsa.setup.A123456789.evil"]{assert!(!candidate(s));}}
 #[test]fn setup_catalog_ignores_full_mirsa(){let mut apps=plist::Dictionary::new();for id in ["com.alaa.mirsa.A123456789",BASE]{let mut m=plist::Dictionary::new();m.insert("CFBundleIdentifier".into(),id.into());apps.insert(id.into(),m.into());}let mut d=plist::Dictionary::new();d.insert("LookupResult".into(),apps.into());let c=crate::install_protocol::catalog_response_target(&d,true).unwrap();assert_eq!(validate(&c).unwrap(),BASE);assert_eq!(crate::install_protocol::catalog_response(&d).unwrap().len(),1);}
 #[test]fn absence_and_ambiguity(){let mut d=plist::Dictionary::new();d.insert("target_kind".into(),"setup".into());d.insert("selected_team".into(),"A123456789".into());let mut apps=plist::Dictionary::new();assert!(select_any(&d,&apps).is_err());d.insert("catalog_complete".into(),true.into());assert_eq!(select_any(&d,&apps).unwrap(),"com.alaa.mirsa.setup.A123456789");apps.insert(BASE.into(),false.into());assert!(select_any(&d,&apps).is_err());}
}

#[cfg(test)]mod session_tests{
 use super::*;
 fn session()->plist::Dictionary{let mut d=plist::Dictionary::new();d.insert("schema".into(),1u64.into());d.insert("recipient_bundle".into(),BASE.into());d.insert("created_at".into(),100u64.into());d.insert("expires_at".into(),3700u64.into());let mut a=plist::Dictionary::new();for k in ["email","spd","token","team","certificate"]{a.insert(k.into(),"synthetic".into());}d.insert("apple_session".into(),a.into());d}
 #[test]fn bounded_expiry_and_exact_recipient(){let d=session();assert!(validate_session(&d,BASE,101).is_ok());assert!(validate_session(&d,BASE,99).is_err());assert!(validate_session(&d,BASE,3700).is_err());assert!(validate_session(&d,"com.alaa.mirsa",101).is_err());let mut d=d;d.insert("expires_at".into(),3701u64.into());assert!(validate_session(&d,BASE,101).is_err());}
 #[test]fn password_and_injected_pairing_rejected(){for k in ["password","pairing_record"]{let mut d=session();d.insert(k.into(),"synthetic".into());assert!(validate_session(&d,BASE,101).is_err());}let mut d=session();d.get_mut("apple_session").unwrap().as_dictionary_mut().unwrap().insert("password".into(),"synthetic".into());assert!(validate_session(&d,BASE,101).is_err());}
}
