//! Native acceptance of a payload anchored to the installed iOS verified profile.
use base64::{engine::general_purpose::STANDARD, Engine};
use rsa::{pkcs8::{DecodePrivateKey, DecodePublicKey}, RsaPrivateKey, RsaPublicKey, traits::PublicKeyParts};
use serde::{Deserialize, Serialize};
use x509_cert::{Certificate, der::{Decode, Encode}};
use std::{ffi::c_char, path::Path};
pub(crate) const STORAGE_KEY: &str = "setup.secure-transfer.v1";
#[derive(Serialize,Deserialize,Clone,zeroize::Zeroize,zeroize::ZeroizeOnDrop)]
#[serde(deny_unknown_fields)]
pub(crate) struct Payload {
 pub schema:u32, pub email:String, pub team:String, pub prefix:String, pub bundle:String,
 pub nonce:String, pub device_udid:String, pub certificate_der:String,
 pub private_key_pkcs8:String, pub pairing_plist:String,
}
fn decode(s:&str,max:usize)->Result<zeroize::Zeroizing<Vec<u8>>,String>{
 if s.len()>((max+2)/3)*4{return Err("Transfer field exceeds limit".into())}
 let b=STANDARD.decode(s).map_err(|_|"Transfer encoding invalid")?;
 if b.len()>max{return Err("Transfer field exceeds limit".into())} Ok(zeroize::Zeroizing::new(b))
}
fn ident(s:&str)->bool{s.len()==10&&s.bytes().all(|b|b.is_ascii_alphanumeric())}
fn field<'a>(d:&'a plist::Dictionary,k:&str)->Option<&'a str>{d.get(k)?.as_string()}
pub(crate) fn parse(json:&str)->Result<Payload,String>{
 if json.len()>2*1024*1024{return Err("Transfer too large".into())}
 let p:Payload=serde_json::from_str(json).map_err(|_|"Transfer schema invalid")?;
 let parts:Vec<_>=p.email.split('@').collect();
 if p.schema!=1 || p.email.len()>254 || !p.email.is_ascii() || p.email.bytes().any(|b|b<=32||b==127) || parts.len()!=2 || parts[0].is_empty() || !parts[1].contains('.') || parts[1].starts_with('.') || parts[1].ends_with('.') || !ident(&p.team) || !ident(&p.prefix) || p.bundle!="com.alaa.mirsa.setup" || p.device_udid.is_empty() || p.device_udid.len()>64 || !p.device_udid.bytes().all(|b|b.is_ascii_hexdigit()||b==b'-') || decode(&p.nonce,32)?.len()!=32 {return Err("Transfer identity invalid".into())}
 Ok(p)
}
fn validate_profile(p:&Payload,d:&plist::Dictionary,now:u64)->Result<(),String>{
 let ent=d.get("Entitlements").and_then(plist::Value::as_dictionary).ok_or("Profile entitlements missing")?;
 let prefixes=d.get("ApplicationIdentifierPrefix").and_then(plist::Value::as_array).ok_or("Profile prefix missing")?;
 if field(ent,"com.apple.developer.team-identifier")!=Some(&p.team) || field(ent,"application-identifier")!=Some(&format!("{}.{}",p.prefix,p.bundle)) || !prefixes.iter().any(|v|v.as_string()==Some(p.prefix.as_str())) {return Err("Transfer does not match installed Setup identity".into())}
 let teams=d.get("TeamIdentifier").and_then(plist::Value::as_array).ok_or("Profile teams missing")?;
 if !teams.iter().any(|v|v.as_string()==Some(p.team.as_str())){return Err("Profile team mismatch".into())}
 for (name,future) in [("CreationDate",true),("ExpirationDate",false)] {
  let date=d.get(name).and_then(plist::Value::as_date).ok_or("Profile lifetime missing")?;
  let seconds=std::time::SystemTime::from(date).duration_since(std::time::UNIX_EPOCH).map_err(|_|"Profile lifetime invalid")?.as_secs();
  if (future && now<seconds)||(!future && now>seconds){return Err("Profile not currently valid".into())}
 }
 let devices=d.get("ProvisionedDevices").and_then(plist::Value::as_array).ok_or("Profile devices missing")?;
 if !devices.iter().any(|v|v.as_string()==Some(p.device_udid.as_str())){return Err("Transfer device not in installed profile".into())}
 let cert=decode(&p.certificate_der,65536)?;
 let certs=d.get("DeveloperCertificates").and_then(plist::Value::as_array).ok_or("Profile certificates missing")?;
 if !certs.iter().any(|v|v.as_data()==Some(cert.as_slice())){return Err("Transfer certificate not in installed profile".into())}
 let leaf=Certificate::from_der(&cert).map_err(|_|"Transfer certificate invalid")?;
 let validity=leaf.tbs_certificate.validity;
 if now<validity.not_before.to_unix_duration().as_secs() || now>validity.not_after.to_unix_duration().as_secs(){return Err("Transfer certificate expired or not yet valid".into())}
 let ous:Vec<_>=leaf.tbs_certificate.subject.0.iter().flat_map(|r|r.0.iter()).filter(|a|a.oid.to_string()=="2.5.4.11").collect();
 if ous.len()!=1 || ous[0].value.value()!=p.team.as_bytes(){return Err("Transfer certificate team invalid".into())}
 let key=RsaPrivateKey::from_pkcs8_der(&decode(&p.private_key_pkcs8,16384)?).map_err(|_|"Transfer RSA key invalid")?;
 if key.n().bits()<2048 || key.n().bits()>8192{return Err("Transfer RSA size invalid".into())}
 key.validate().map_err(|_|"Transfer RSA key invalid")?;
 let public=RsaPublicKey::from_public_key_der(&leaf.tbs_certificate.subject_public_key_info.to_der().map_err(|_|"Transfer public key invalid")?).map_err(|_|"Transfer public key invalid")?;
 if RsaPublicKey::from(&key)!=public{return Err("Transfer key and certificate mismatch".into())}
 let pairing=decode(&p.pairing_plist,1024*1024)?;
 // Parse only well-formed plist before library parsers (which may emit diagnostics).
 plist::Value::from_reader(std::io::Cursor::new(pairing.as_slice())).map_err(|_|"Transfer pairing invalid")?;
 if let Ok(record)=idevice::pairing_file::PairingFile::from_bytes(&pairing){
  if record.udid.as_ref().is_some_and(|u|u!=&p.device_udid){return Err("Transfer pairing device mismatch".into())}
 }else if idevice::remote_pairing::RpPairingFile::from_bytes(&pairing).is_err(){return Err("Transfer pairing invalid".into())}
 Ok(())
}
pub(crate) fn validate(json:&str,path:&Path)->Result<Payload,String>{
 let p=parse(json)?;
 let meta=std::fs::metadata(path).map_err(|_|"Setup profile unavailable")?;
 if meta.len()>4*1024*1024{return Err("Setup profile exceeds limit".into())}
 let bytes=std::fs::read(path).map_err(|_|"Setup profile unavailable")?;
 let profile=apple_codesign_quick::ProvisioningProfile::parse(&bytes).map_err(|_|"Setup profile invalid")?;
 let now=std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_err(|_|"Clock unavailable")?.as_secs();
 validate_profile(&p,profile.plist(),now)?; Ok(p)
}
pub(crate) fn own_profile()->Result<std::path::PathBuf,String>{Ok(std::env::current_exe().map_err(|_|"Setup path unavailable")?.parent().ok_or("Setup path unavailable")?.join("embedded.mobileprovision"))}
pub(crate) fn binding(p:&Payload,email:&str,team:&str,udid:&str)->Result<(),String>{
 if p.email!=email || p.team!=team || p.device_udid!=udid{return Err("Imported identity does not match account, team or connected device".into())} Ok(())
}
#[no_mangle]
pub unsafe extern "C" fn al_sl_validate_setup_transfer(json:*const c_char,path:*const c_char,out:*mut *mut c_char,error:*mut *mut c_char)->i32{
 if !out.is_null(){*out=std::ptr::null_mut()} if !error.is_null(){*error=std::ptr::null_mut()}
 let result=std::panic::catch_unwind(||{
  if json.is_null() || path.is_null() || libc::strnlen(json,2*1024*1024+1)>2*1024*1024 || libc::strnlen(path,4097)>4096{return Err("Transfer input exceeds bounds".into())}
  let j=zeroize::Zeroizing::new(crate::ffi_util::opt_str(json,""));let path=crate::ffi_util::opt_str(path,"");
  validate(&j,Path::new(&path)).and_then(|p|serde_json::to_string(&p).map_err(|_|"Transfer serialization failed".into()))
 }).unwrap_or_else(|_|Err("Transfer validation failed".into()));
 match result{Ok(s)=>{if !out.is_null(){*out=crate::ffi_util::cstr(s)}0},Err(e)=>{if !error.is_null(){*error=crate::ffi_util::cstr(e)}1}}
}

use std::sync::{Mutex,OnceLock};
static ACTIVE:OnceLock<Mutex<Option<Payload>>>=OnceLock::new();
fn active()->&'static Mutex<Option<Payload>>{ACTIVE.get_or_init(||Mutex::new(None))}
pub(crate) struct KeyUseGuard;
impl Drop for KeyUseGuard{fn drop(&mut self){if let Ok(mut a)=active().lock(){*a=None}}}
pub(crate) fn authorize(p:Payload)->Result<KeyUseGuard,String>{*active().lock().map_err(|_|"Import lock unavailable")?=Some(p);Ok(KeyUseGuard)}
fn key_path(email:&str)->String{use sha2::{Digest,Sha256};format!("{}/key",hex::encode(Sha256::digest(email.as_bytes())))}
// A matching imported key may only be observed while this install's live-device
// binding is authorized. Never persist it into generic isideload key storage.
pub(crate) fn imported_key(key:&str,committed:Option<&str>)->Result<Option<String>,String>{
 let Some(json)=committed else{return Ok(None)};
 let p=parse(json)?;
 if key!=key_path(&p.email){return Ok(None)}
 let a=active().lock().map_err(|_|"Import lock unavailable")?;
 let authorized=a.as_ref().ok_or("Imported key requires connected device validation")?;
 if authorized.email!=p.email || authorized.team!=p.team || authorized.nonce!=p.nonce || authorized.private_key_pkcs8!=p.private_key_pkcs8{return Err("Import changed during installation".into())}
 Ok(Some(authorized.private_key_pkcs8.clone()))
}
pub(crate) fn reserved_key(key:&str,committed:Option<&str>)->Result<bool,String>{Ok(match committed{Some(j)=>key==key_path(&parse(j)?.email),None=>false})}
#[cfg(test)] mod tests {
 use super::*;
 use rsa::pkcs8::EncodePrivateKey;
 fn fixture()->(Payload,plist::Dictionary,u64){
  static F:OnceLock<(Payload,plist::Dictionary,u64)>=OnceLock::new();
  F.get_or_init(||{
   let key=RsaPrivateKey::new(&mut rsa::rand_core::OsRng,2048).unwrap();
   let der=key.to_pkcs8_der().unwrap();
   let signing=rcgen::KeyPair::from_pkcs8_der_and_sign_algo(&der.as_bytes().into(),&rcgen::PKCS_RSA_SHA256).unwrap();
   let mut params=rcgen::CertificateParams::new(Vec::<String>::new()).unwrap();
   params.distinguished_name.push(rcgen::DnType::OrganizationalUnitName,"A1B2C3D4E5");
   let cert=params.self_signed(&signing).unwrap();
   let pairing=idevice::remote_pairing::RpPairingFile::generate("synthetic-test-only").to_bytes();
   let p=Payload{schema:1,email:"synthetic@example.invalid".into(),team:"A1B2C3D4E5".into(),prefix:"P1R2E3F4I5".into(),bundle:"com.alaa.mirsa.setup".into(),nonce:STANDARD.encode([7;32]),device_udid:"00000000-0011223344556677".into(),certificate_der:STANDARD.encode(cert.der()),private_key_pkcs8:STANDARD.encode(der.as_bytes()),pairing_plist:STANDARD.encode(pairing)};
   let mut ent=plist::Dictionary::new();ent.insert("com.apple.developer.team-identifier".into(),p.team.clone().into());ent.insert("application-identifier".into(),format!("{}.{}",p.prefix,p.bundle).into());
   let mut d=plist::Dictionary::new();d.insert("Entitlements".into(),ent.into());
   for (k,v) in [("TeamIdentifier",p.team.clone()),("ApplicationIdentifierPrefix",p.prefix.clone()),("ProvisionedDevices",p.device_udid.clone())]{d.insert(k.into(),plist::Value::Array(vec![v.into()]));}
   d.insert("DeveloperCertificates".into(),plist::Value::Array(vec![plist::Value::Data(cert.der().to_vec())]));
   for (k,t) in [("CreationDate",1_600_000_000),("ExpirationDate",2_000_000_000)]{d.insert(k.into(),plist::Value::Date((std::time::UNIX_EPOCH+std::time::Duration::from_secs(t)).into()));}
   (p,d,1_800_000_000)
  }).clone()
 }
 fn repin(p:&mut Payload,d:&mut plist::Dictionary,team:&str,before:i32,after:i32){
  let key=STANDARD.decode(&p.private_key_pkcs8).unwrap();
  let signing=rcgen::KeyPair::from_pkcs8_der_and_sign_algo(&key.as_slice().into(),&rcgen::PKCS_RSA_SHA256).unwrap();
  let mut params=rcgen::CertificateParams::new(Vec::<String>::new()).unwrap();
  params.distinguished_name.push(rcgen::DnType::OrganizationalUnitName,team);
  params.not_before=rcgen::date_time_ymd(before,1,1);params.not_after=rcgen::date_time_ymd(after,1,1);
  let cert=params.self_signed(&signing).unwrap();p.certificate_der=STANDARD.encode(cert.der());
  d.insert("DeveloperCertificates".into(),plist::Value::Array(vec![plist::Value::Data(cert.der().to_vec())]));
 }
 #[test] fn certificate_time_is_enforced(){let(mut p,mut d,t)=fixture();repin(&mut p,&mut d,"A1B2C3D4E5",2000,2001);assert!(validate_profile(&p,&d,t).unwrap_err().contains("expired"));repin(&mut p,&mut d,"A1B2C3D4E5",2040,2041);assert!(validate_profile(&p,&d,t).unwrap_err().contains("not yet valid"));}
 #[test] fn certificate_ou_is_enforced(){let(mut p,mut d,t)=fixture();repin(&mut p,&mut d,"F1F2F3F4F5",2000,2040);assert!(validate_profile(&p,&d,t).unwrap_err().contains("team invalid"));}
 #[test] fn malformed_certificate_is_enforced(){let(mut p,mut d,t)=fixture();p.certificate_der=STANDARD.encode([1,2,3]);d.insert("DeveloperCertificates".into(),plist::Value::Array(vec![plist::Value::Data(vec![1,2,3])]));assert!(validate_profile(&p,&d,t).unwrap_err().contains("certificate invalid"));}
 #[test] fn valid_synthetic_rsa_profile_anchor(){let(p,d,t)=fixture();assert!(validate_profile(&p,&d,t).is_ok());}
 #[test] fn malformed_schema_and_unknown_fields(){let(p,_,_)=fixture();let mut v=serde_json::to_value(&p).unwrap();v["password"]="forbidden".into();assert!(parse(&v.to_string()).is_err());assert!(parse("{}").is_err());}
 #[test] fn bounds_and_identity(){let(p,_,_)=fixture();for (k,v) in [("nonce","AA=="),("team","BAD"),("bundle","com.attacker"),("device_udid","../device"),("email","invalid")]{let mut j=serde_json::to_value(&p).unwrap();j[k]=v.into();assert!(parse(&j.to_string()).is_err(),"{k}");}assert!(decode(&"A".repeat(30000),16384).is_err());}
 #[test] fn exact_cert_pin_required(){let(p,mut d,t)=fixture();d.insert("DeveloperCertificates".into(),plist::Value::Array(vec![]));assert!(validate_profile(&p,&d,t).unwrap_err().contains("not in installed profile"));}
 #[test] fn wrong_private_key(){let(mut p,d,t)=fixture();let key=RsaPrivateKey::new(&mut rsa::rand_core::OsRng,2048).unwrap();p.private_key_pkcs8=STANDARD.encode(key.to_pkcs8_der().unwrap().as_bytes());assert!(validate_profile(&p,&d,t).unwrap_err().contains("mismatch"));}
 #[test] fn malformed_private_key(){let(mut p,d,t)=fixture();p.private_key_pkcs8=STANDARD.encode([1,2,3]);assert!(validate_profile(&p,&d,t).is_err());}
 #[test] fn invalid_pairing(){let(mut p,d,t)=fixture();p.pairing_plist=STANDARD.encode(b"not plist");assert!(validate_profile(&p,&d,t).is_err());}
 #[test] fn missing_profile_device_and_wrong_team(){let(p,mut d,t)=fixture();d.remove("ProvisionedDevices");assert!(validate_profile(&p,&d,t).is_err());let(p,mut d,t)=fixture();d.insert("TeamIdentifier".into(),plist::Value::Array(vec!["OTHER".into()]));assert!(validate_profile(&p,&d,t).is_err());}
 #[test] fn validity_limits(){let(p,d,_)=fixture();assert!(validate_profile(&p,&d,1).is_err());assert!(validate_profile(&p,&d,20_000_000_000).is_err());}
 #[test] fn runtime_device_account_team_binding(){let(p,_,_)=fixture();assert!(binding(&p,&p.email,&p.team,&p.device_udid).is_ok());assert!(binding(&p,&p.email,&p.team,"BAD").is_err());assert!(binding(&p,"other@example.invalid",&p.team,&p.device_udid).is_err());assert!(binding(&p,&p.email,"OTHER",&p.device_udid).is_err());}
 #[test] fn exact_hash_import_gate(){let(p,_,_)=fixture();let j=serde_json::to_string(&p).unwrap();let path=key_path(&p.email);assert!(imported_key(&path,Some(&j)).is_err());assert!(imported_key("other/key",Some(&j)).unwrap().is_none());{let _guard=authorize(p.clone()).unwrap();assert_eq!(imported_key(&path,Some(&j)).unwrap(),Some(p.private_key_pkcs8.clone()));}assert!(imported_key(&path,Some(&j)).is_err());}
}
