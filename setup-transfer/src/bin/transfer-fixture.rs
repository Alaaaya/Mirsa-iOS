//! Synthetic cryptographic interop only. No production identity inputs accepted.
use base64::{Engine, engine::general_purpose::STANDARD as B64};
use hpke::{Kem, Serializable, kem::DhP256HkdfSha256 as K};
use mirsa_setup_transfer::{Challenge, Input, Envelope, BUNDLE, seal};
use std::{io::Write,os::unix::fs::OpenOptionsExt};
fn main()->Result<(),Box<dyn std::error::Error>> {
 let path=std::env::args().nth(1).ok_or("output path required")?;
 if std::env::args().len()!=2 {return Err("one output path required".into())}
 let(sk,pk)=K::gen_keypair();
 let c=Challenge {schema:1,purpose:"mirsa-setup-transfer".into(),bundle:BUNDLE.into(),team:"ABCDEFGHIJ".into(),prefix:"0123456789".into(),nonce:B64.encode([23;32]),created_at:2000000000,expires_at:2000000600,recipient_key:B64.encode(pk.to_bytes())};
 let i=Input {schema:1,email:"synthetic@example.invalid".into(),team:c.team.clone(),prefix:c.prefix.clone(),bundle:BUNDLE.into(),device_udid:"00000000-0123456789ABCDEF".into(),certificate_der:B64.encode(b"SYNTHETIC-CERT-NOT-VALID"),private_key_pkcs8:B64.encode(b"SYNTHETIC-RSA-NOT-VALID"),pairing_plist:B64.encode(b"SYNTHETIC-PAIRING-NOT-VALID")};
 let challenge=serde_json::to_vec(&c)?;
 let sealed=seal(&challenge,&i,&i.device_udid,2000000001)?;
 let envelope:Envelope=serde_json::from_slice(&sealed)?;
 let enc=<K as Kem>::EncappedKey::from_bytes(&B64.decode(&envelope.encapsulated_key)?)?;
 let mut ctx=hpke::setup_receiver::<hpke::aead::AesGcm256,hpke::kdf::HkdfSha256,K>(&hpke::OpModeR::Base,&sk,&enc,mirsa_setup_transfer::INFO)?;
 let plain=zeroize::Zeroizing::new(ctx.open(&B64.decode(&envelope.ciphertext)?,&challenge)?);
 let fixture=serde_json::json!({"schema":1,"receiver_private_key":B64.encode(sk.to_bytes()),"challenge":B64.encode(&challenge),"payload":B64.encode(&*plain),"envelope":envelope});
 let bytes=zeroize::Zeroizing::new(serde_json::to_vec_pretty(&fixture)?);
 let mut file=std::fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(path)?;
 file.write_all(&bytes)?;file.sync_all()?; Ok(())
}
use hpke::Deserializable;
