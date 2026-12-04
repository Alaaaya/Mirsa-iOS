//! Setup-only sealed transfer. Caller must obtain challenge through trusted VendContainer.
use base64::{Engine, engine::general_purpose::STANDARD as B64};
use hpke::{aead::AesGcm256, kdf::HkdfSha256, kem::DhP256HkdfSha256, Deserializable, Serializable, Kem, OpModeS};
use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};
pub const BUNDLE: &str = "com.alaa.mirsa.setup";
pub const INFO: &[u8] = b"MIRSA_SETUP_TRANSFER_V1";
pub const DIRECTORY: &str = "Library/Application Support/MirsaSetupTransfer";
pub const MAX_CHALLENGE: usize = 8192;
pub const MAX_ENVELOPE: usize = 3 * 1024 * 1024;
type K = DhP256HkdfSha256;
#[derive(Debug, PartialEq)]
pub struct Invalid;
impl std::fmt::Display for Invalid { fn fmt(&self, f:&mut std::fmt::Formatter<'_>)->std::fmt::Result { f.write_str("Setup secure transfer validation failed") } }
impl std::error::Error for Invalid {}
#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Challenge {
 pub schema: u8, pub purpose:String, pub bundle:String, pub team:String, pub prefix:String,
 pub nonce:String, pub created_at:u64, pub expires_at:u64, pub recipient_key:String
}
#[derive(Deserialize, Serialize, Zeroize, ZeroizeOnDrop)]
#[serde(deny_unknown_fields)]
pub struct Input {
 pub schema:u8, pub email:String, pub team:String, pub prefix:String, pub bundle:String,
 pub device_udid:String, pub certificate_der:String, pub private_key_pkcs8:String, pub pairing_plist:String
}
#[derive(Serialize)]
struct Payload<'a> {
 schema:u8, email:&'a str, team:&'a str, prefix:&'a str, bundle:&'a str, nonce:&'a str,
 device_udid:&'a str, certificate_der:&'a str, private_key_pkcs8:&'a str, pairing_plist:&'a str
}
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Envelope { pub schema:u8, pub context:String, pub encapsulated_key:String, pub ciphertext:String }
fn identifier(s:&str)->bool { s.len()==10 && s.bytes().all(|b| b.is_ascii_alphanumeric()) }
fn decoded(s:&str,max:usize)->Result<Zeroizing<Vec<u8>>,Invalid> {
 if s.len() > max.div_ceil(3)*4 {return Err(Invalid)}
 let b=Zeroizing::new(B64.decode(s).map_err(|_|Invalid)?);
 if b.is_empty() || b.len()>max || B64.encode(&*b)!=s {return Err(Invalid)}
 Ok(b)
}
pub fn validate(raw:&[u8], input:&Input, actual_udid:&str, now:u64)->Result<Challenge,Invalid> {
 if raw.is_empty() || raw.len()>MAX_CHALLENGE { return Err(Invalid) }
 let c:Challenge=serde_json::from_slice(raw).map_err(|_|Invalid)?;
 if c.schema!=1 || c.purpose!="mirsa-setup-transfer" || c.bundle!=BUNDLE ||
 !identifier(&c.team) || !identifier(&c.prefix) ||
 c.created_at>now || c.expires_at<=now || c.expires_at<=c.created_at ||
 c.expires_at-c.created_at>600 || decoded(&c.nonce,32)?.len()!=32 {return Err(Invalid)}
 if input.schema!=1 || input.bundle!=BUNDLE || input.team!=c.team || input.prefix!=c.prefix ||
 input.device_udid!=actual_udid || actual_udid.is_empty() || actual_udid.len()>64 ||
 !actual_udid.bytes().all(|b| b.is_ascii_hexdigit() || b==b'-') ||
 input.email.is_empty() || input.email.len()>254 || !input.email.contains('@') ||
 input.email.chars().any(char::is_control) {return Err(Invalid)}
 decoded(&input.certificate_der,65536)?;
 decoded(&input.private_key_pkcs8,16384)?;
 decoded(&input.pairing_plist,1024*1024)?;
 let pk=decoded(&c.recipient_key,65)?;
 if pk.len()!=65 || pk[0]!=4 || <K as Kem>::PublicKey::from_bytes(&pk).is_err() {return Err(Invalid)}
 Ok(c)
}
pub fn seal(raw:&[u8], input:&Input, actual_udid:&str, now:u64)->Result<Vec<u8>,Invalid> {
 let c=validate(raw,input,actual_udid,now)?;
 let pk=<K as Kem>::PublicKey::from_bytes(&decoded(&c.recipient_key,65)?).map_err(|_|Invalid)?;
 let payload=Payload {schema:1,email:&input.email,team:&c.team,prefix:&c.prefix,bundle:BUNDLE,nonce:&c.nonce,
 device_udid:actual_udid,certificate_der:&input.certificate_der,private_key_pkcs8:&input.private_key_pkcs8,pairing_plist:&input.pairing_plist};
 let plain=Zeroizing::new(serde_json::to_vec(&payload).map_err(|_|Invalid)?);
 let (enc,mut ctx)=hpke::setup_sender::<AesGcm256,HkdfSha256,K>(&OpModeS::Base,&pk,INFO).map_err(|_|Invalid)?;
 let ciphertext=ctx.seal(&plain,raw).map_err(|_|Invalid)?;
 let out=serde_json::to_vec(&Envelope{schema:1,context:B64.encode(raw),encapsulated_key:B64.encode(enc.to_bytes()),ciphertext:B64.encode(ciphertext)}).map_err(|_|Invalid)?;
 if out.len()>MAX_ENVELOPE {return Err(Invalid)} Ok(out)
}
#[cfg(test)]
mod tests {
 use super::*;
 fn fixture()->(Vec<u8>,Input,<K as Kem>::PrivateKey) {
 let(sk,pk)=K::gen_keypair();
 let c=Challenge{schema:1,purpose:"mirsa-setup-transfer".into(),bundle:BUNDLE.into(),team:"ABCDEFGHIJ".into(),prefix:"0123456789".into(),nonce:B64.encode([7;32]),created_at:1000,expires_at:1600,recipient_key:B64.encode(pk.to_bytes())};
 let i=Input{schema:1,email:"test@example.invalid".into(),team:c.team.clone(),prefix:c.prefix.clone(),bundle:BUNDLE.into(),device_udid:"00000000-1234ABCDEF".into(),certificate_der:B64.encode(b"synthetic-cert"),private_key_pkcs8:B64.encode(b"synthetic-key"),pairing_plist:B64.encode(b"synthetic-pairing")};
 (serde_json::to_vec(&c).unwrap(),i,sk)
 }
 #[test] fn roundtrip_and_tamper() {
 let(raw,i,sk)=fixture(); let e:Envelope=serde_json::from_slice(&seal(&raw,&i,&i.device_udid,1001).unwrap()).unwrap();
 let enc=<K as Kem>::EncappedKey::from_bytes(&B64.decode(e.encapsulated_key).unwrap()).unwrap();
 let mut ctx=hpke::setup_receiver::<AesGcm256,HkdfSha256,K>(&hpke::OpModeR::Base,&sk,&enc,INFO).unwrap();
 let ct=B64.decode(e.ciphertext).unwrap();
 let p=Zeroizing::new(ctx.open(&ct,&raw).unwrap());
 let v:serde_json::Value=serde_json::from_slice(&p).unwrap();assert_eq!(v["nonce"],B64.encode([7;32])); assert_eq!(v.as_object().unwrap().len(),10);
 let mut ctx=hpke::setup_receiver::<AesGcm256,HkdfSha256,K>(&hpke::OpModeR::Base,&sk,&enc,INFO).unwrap();
 assert!(ctx.open(&ct,b"tampered").is_err());
 let second=seal(&raw,&i,&i.device_udid,1001).unwrap(); assert_ne!(B64.encode(enc.to_bytes()),serde_json::from_slice::<Envelope>(&second).unwrap().encapsulated_key);
 }
 #[test] fn reject_boundaries_and_unknown_duplicate_fields() {
 let(raw,mut i,_)=fixture();
 for t in [999,1600,2000] {assert!(seal(&raw,&i,&i.device_udid,t).is_err())}
 assert!(seal(&raw,&i,"other",1001).is_err());
 i.team="OTHER00000".into();assert!(seal(&raw,&i,&i.device_udid,1001).is_err()); i.team="ABCDEFGHIJ".into();
 for (key,value) in [("expires_at",serde_json::json!(1601)),("purpose",serde_json::json!("other")),("recipient_key",serde_json::json!(B64.encode([4;65]))),("nonce",serde_json::json!("x")),("extra",serde_json::json!(1))] {
 let mut v:serde_json::Value=serde_json::from_slice(&raw).unwrap();v[key]=value;
 assert!(seal(&serde_json::to_vec(&v).unwrap(),&i,&i.device_udid,1001).is_err());
 }
 let dup=String::from_utf8(raw.clone()).unwrap().replacen("{","{\"schema\":1,",1);
 assert!(seal(dup.as_bytes(),&i,&i.device_udid,1001).is_err());
 i.private_key_pkcs8=B64.encode(vec![0u8;16385]);assert!(seal(&raw,&i,&i.device_udid,1001).is_err());
 }
}
