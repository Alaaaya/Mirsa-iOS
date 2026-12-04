//! Structural credential inspection is mandatory even before authority adapters.
//! A valid self-signed certificate NEVER grants Apple or account authorization.
use super::{Error,Result,Payload,raw_pairing};
use rsa::{RsaPrivateKey,RsaPublicKey,BigUint,traits::{PublicKeyParts,PrivateKeyParts},
    pkcs8::{DecodePrivateKey,EncodePrivateKey},pkcs1::DecodeRsaPublicKey};
use x509_cert::{Certificate,der::{Decode,Encode}};

pub struct InspectedCredentials {
    pub pairing:raw_pairing::RawPairing,
    pub certificate:Certificate,
    // RSA's own maintained drop implementation zeroizes private components.
    pub private_key:RsaPrivateKey,
}
pub fn inspect(p:&Payload<'_>,live:&str,now:u64)->Result<InspectedCredentials>{
    let pairing=raw_pairing::validate(p.pairing,live)?;
    let certificate=Certificate::from_der(p.certificate).map_err(|_|Error::Payload)?;
    if certificate.to_der().map_err(|_|Error::Payload)?!=p.certificate{return Err(Error::Payload)}
    let validity=&certificate.tbs_certificate.validity;
    if now<validity.not_before.to_unix_duration().as_secs()||
        now>=validity.not_after.to_unix_duration().as_secs(){return Err(Error::Expired)}
    // Strict PKCS8 ONLY. No legacy PKCS1 fallback and no trailing DER.
    let private_key=RsaPrivateKey::from_pkcs8_der(p.key).map_err(|_|Error::Payload)?;
    if private_key.to_pkcs8_der().map_err(|_|Error::Payload)?.as_bytes()!=p.key||
        private_key.n().bits()<2048||private_key.n().bits()>4096||
        private_key.e()!=&BigUint::from(65537u32)||private_key.primes().len()!=2{
        return Err(Error::Payload)
    }
    private_key.validate().map_err(|_|Error::Payload)?;
    let spki=&certificate.tbs_certificate.subject_public_key_info;
    if spki.algorithm.oid.to_string()!="1.2.840.113549.1.1.1"||
        spki.algorithm.parameters.as_ref().is_some_and(|v|v.to_der().ok().as_deref()!=Some(&[5,0])){
        return Err(Error::Payload)
    }
    let public=RsaPublicKey::from_pkcs1_der(spki.subject_public_key.as_bytes().ok_or(Error::Payload)?)
        .map_err(|_|Error::Payload)?;
    if public!=RsaPublicKey::from(&private_key){return Err(Error::Payload)}
    Ok(InspectedCredentials{pairing,certificate,private_key})
}
