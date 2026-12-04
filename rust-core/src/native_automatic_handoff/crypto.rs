//! Real maintained primitives, not credential or channel authority.
use super::{Error,Result,Envelope,Frames};
use aes_gcm::{Aes256Gcm,Nonce,KeyInit,aead::{Aead,Payload}};
use hkdf::Hkdf;
use sha2::{Digest,Sha256};
use x25519_dalek::{PublicKey,StaticSecret};
use zeroize::Zeroizing;

fn frame(parts:&[&[u8]])->Result<Vec<u8>> {
    let mut out=Vec::new();
    for p in parts {
        let n=u32::try_from(p.len()).map_err(|_|Error::Bound)?;
        out.extend(n.to_be_bytes());out.extend(*p);
    } Ok(out)
}
/// RFC7748 canonical encoding is required in addition to rejecting zero exchange.
/// Dalek accepts aliases by masking/reducing; protocol v4 deliberately does not.
pub fn canonical_x25519(bytes:&[u8;32])->Result<()> {
    let mut prime=[255u8;32];prime[0]=237;prime[31]=127;
    if bytes.iter().rev().cmp(prime.iter().rev())!=std::cmp::Ordering::Less {
        return Err(Error::Payload)
    } Ok(())
}
pub fn open(secret:&StaticSecret,envelope:&Envelope<'_>)->Result<Zeroizing<Vec<u8>>> {
    canonical_x25519(&envelope.aad.sender)?;
    canonical_x25519(&envelope.aad.request.recipient)?;
    if PublicKey::from(secret).as_bytes()!=&envelope.aad.request.recipient{return Err(Error::Identity)}
    let sender=PublicKey::from(envelope.aad.sender);
    let shared=secret.diffie_hellman(&sender);
    if !shared.was_contributory(){return Err(Error::Payload)}
    let mut key=Zeroizing::new([0u8;32]);
    let info=frame(&[b"MirsaNativeRefresh/v4/key",&Sha256::digest(envelope.aad_raw)])?;
    Hkdf::<Sha256>::new(Some(&envelope.aad.request.id),shared.as_bytes())
        .expand(&info,key.as_mut()).map_err(|_|Error::Payload)?;
    let cipher=Aes256Gcm::new_from_slice(key.as_ref()).map_err(|_|Error::Payload)?;
    let mut combined=Vec::with_capacity(envelope.ciphertext.len()+16);
    combined.extend(envelope.ciphertext);combined.extend(envelope.tag);
    let nonce=Nonce::try_from(envelope.nonce.as_slice()).map_err(|_|Error::Payload)?;
    let plain=cipher.decrypt(&nonce,Payload{msg:&combined,aad:envelope.aad_raw}).map_err(|_|Error::Payload)?;
    Ok(Zeroizing::new(plain))
}
/// Prove complete length-framed container consumption, not truncated read success.
pub fn bounded_complete_chunks(chunks:impl IntoIterator<Item=Result<Vec<u8>>>,max:usize,
    explicit_eof:bool)->Result<Vec<u8>>{
    let mut out=Vec::new();
    for chunk in chunks {
        let chunk=chunk?;
        if out.len().checked_add(chunk.len()).ok_or(Error::Bound)?>max{return Err(Error::Bound)}
        out.extend(chunk);
    }
    if !explicit_eof{return Err(Error::Channel)}Ok(out)
}
/// Kept separate from wire parser to make future unknown-field broadening visible.
pub fn field_count(raw:&[u8],bound:usize)->Result<usize>{
    let mut f=Frames::new(raw,bound)?;let mut count=0;
    while f.at<raw.len(){f.field(bound)?;count+=1;}f.finish()?;Ok(count)
}
