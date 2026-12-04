//! Strict, pinned-peer verification for the native self-refresh transport.
//! No network, file access, logging, host signing or trust-on-first-use occurs here.
use chacha20poly1305::{aead::Aead, ChaCha20Poly1305, KeyInit, Nonce};
use ed25519_dalek::{Signature, VerifyingKey};
use hkdf::Hkdf;
use sha2::Sha512;
use x25519_dalek::{PublicKey, StaticSecret};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PeerVerificationError {
    Malformed,
    MissingTrust,
    InvalidExchange,
    Authentication,
}

/// Only a successful authenticated exchange can construct this capability.
/// Deliberately neither Debug nor Serialize: it contains session key material.
pub struct VerifiedPeer {
    shared_secret: [u8; 32],
    verify_key: [u8; 32],
    peer_ephemeral: [u8; 32],
}
impl VerifiedPeer {
    pub(super) fn shared_secret(&self) -> &[u8; 32] { &self.shared_secret }
    pub(super) fn verify_key(&self) -> &[u8; 32] { &self.verify_key }
    pub(super) fn peer_ephemeral(&self) -> &[u8; 32] { &self.peer_ephemeral }
}

// The verify messages fit one TLV8 chunk for each allowed field. Fragmentation
// is not required for 32-byte keys, 64-byte signatures or <=128-byte identifiers.
// Rejecting all repeated types also rejects separated duplicate field attacks.
fn fields<'a>(data: &'a [u8], allowed: &[u8]) -> Result<Vec<(u8, &'a [u8])>, PeerVerificationError> {
    if data.is_empty() || data.len() > 512 { return Err(PeerVerificationError::Malformed); }
    let mut result = Vec::new();
    let mut offset = 0;
    while offset < data.len() {
        if data.len() - offset < 2 { return Err(PeerVerificationError::Malformed); }
        let kind = data[offset];
        let length = data[offset + 1] as usize;
        offset += 2;
        if length == 0 || !allowed.contains(&kind) || result.iter().any(|(k, _)| *k == kind)
            || length > data.len() - offset { return Err(PeerVerificationError::Malformed); }
        result.push((kind, &data[offset..offset + length]));
        offset += length;
    }
    if result.len() != allowed.len() { return Err(PeerVerificationError::Malformed); }
    Ok(result)
}
fn field<'a>(fields: &[(u8, &'a [u8])], kind: u8) -> Result<&'a [u8], PeerVerificationError> {
    fields.iter().find(|(k, _)| *k == kind).map(|(_, v)| *v).ok_or(PeerVerificationError::Malformed)
}

/// Verify M2 against a previously approved peer, before granting access to the
/// M3 host-signing path. Peer signature covers device ephemeral || peer ID ||
/// host ephemeral, not the reflected M3 host transcript. HKDF-SHA512 and empty
/// AEAD AAD match Pair Verify; nonce is four zero bytes followed by PV-Msg02.
/// See pinned Apple HAPPairingPairVerifyGetM2 reference in research document.
pub fn verify_m2(
    host_secret: &StaticSecret,
    pinned_identifier: &[u8],
    pinned_key: &VerifyingKey,
    message: &[u8],
) -> Result<VerifiedPeer, PeerVerificationError> {
    if pinned_identifier.is_empty() || pinned_identifier.len() > 128
        || pinned_identifier.iter().any(|b| *b < 0x21 || *b > 0x7e)
        || pinned_key.is_weak() { return Err(PeerVerificationError::MissingTrust); }
    let outer = fields(message, &[6, 3, 5])?;
    if field(&outer, 6)? != [2] { return Err(PeerVerificationError::Malformed); }
    let peer_bytes: [u8; 32] = field(&outer, 3)?.try_into().map_err(|_| PeerVerificationError::Malformed)?;
    let host_public = PublicKey::from(host_secret);
    if peer_bytes == *host_public.as_bytes() { return Err(PeerVerificationError::InvalidExchange); }
    let shared = host_secret.diffie_hellman(&PublicKey::from(peer_bytes));
    if !shared.was_contributory() { return Err(PeerVerificationError::InvalidExchange); }
    let mut key = [0; 32];
    Hkdf::<Sha512>::new(Some(b"Pair-Verify-Encrypt-Salt"), shared.as_bytes())
        .expand(b"Pair-Verify-Encrypt-Info", &mut key).map_err(|_| PeerVerificationError::InvalidExchange)?;
    let encrypted = field(&outer, 5)?;
    if encrypted.len() < 16 || encrypted.len() > 212 { return Err(PeerVerificationError::Malformed); }
    let cipher = ChaCha20Poly1305::new_from_slice(&key).map_err(|_| PeerVerificationError::InvalidExchange)?;
    let plaintext = cipher.decrypt(Nonce::from_slice(b"\0\0\0\0PV-Msg02"), encrypted)
        .map_err(|_| PeerVerificationError::Authentication)?;
    let inner = fields(&plaintext, &[1, 10])?;
    let identifier = field(&inner, 1)?;
    if identifier != pinned_identifier { return Err(PeerVerificationError::Authentication); }
    let signature = Signature::from_slice(field(&inner, 10)?)
        .map_err(|_| PeerVerificationError::Malformed)?;
    let mut transcript = Vec::with_capacity(64 + identifier.len());
    transcript.extend_from_slice(&peer_bytes);
    transcript.extend_from_slice(identifier);
    transcript.extend_from_slice(host_public.as_bytes());
    pinned_key.verify_strict(&transcript, &signature).map_err(|_| PeerVerificationError::Authentication)?;
    Ok(VerifiedPeer { shared_secret: *shared.as_bytes(), verify_key: key, peer_ephemeral: peer_bytes })
}

#[cfg(test)]
mod tests {
    use super::*;
    use ed25519_dalek::{Signer, SigningKey};
    fn tlv(fields: &[(u8, &[u8])]) -> Vec<u8> {
        let mut out = Vec::new();
        for (kind, value) in fields { out.extend([*kind, value.len() as u8]); out.extend_from_slice(value); }
        out
    }
    fn fixture(inner_override: Option<Vec<u8>>, reverse: bool, nonce: &[u8; 12]) -> (StaticSecret, SigningKey, Vec<u8>) {
        let host = StaticSecret::from([7; 32]);
        let peer = StaticSecret::from([11; 32]);
        let signing = SigningKey::from_bytes(&[13; 32]);
        let hp = PublicKey::from(&host);
        let pp = PublicKey::from(&peer);
        let mut transcript = Vec::new();
        transcript.extend_from_slice(if reverse { hp.as_bytes() } else { pp.as_bytes() });
        transcript.extend_from_slice(b"saved-peer");
        transcript.extend_from_slice(if reverse { pp.as_bytes() } else { hp.as_bytes() });
        let sig = signing.sign(&transcript);
        let inner = inner_override.unwrap_or_else(|| tlv(&[(1, b"saved-peer"), (10, &sig.to_bytes())]));
        let shared = peer.diffie_hellman(&hp);
        let mut key = [0; 32];
        Hkdf::<Sha512>::new(Some(b"Pair-Verify-Encrypt-Salt"), shared.as_bytes())
            .expand(b"Pair-Verify-Encrypt-Info", &mut key).unwrap();
        let encrypted = ChaCha20Poly1305::new_from_slice(&key).unwrap().encrypt(Nonce::from_slice(nonce), inner.as_slice()).unwrap();
        let message = tlv(&[(6, &[2]), (3, pp.as_bytes()), (5, &encrypted)]);
        (host, signing, message)
    }
    fn assert_bad(host: &StaticSecret, key: &VerifyingKey, id: &[u8], message: &[u8]) {
        let mut host_sign_called = false;
        let result = verify_m2(host, id, key, message).map(|_| { host_sign_called = true; });
        assert!(result.is_err());
        assert!(!host_sign_called);
    }
    #[test] fn authenticated_peer_yields_capability() {
        let (host, signer, m2) = fixture(None, false, b"\0\0\0\0PV-Msg02");
        let verified = verify_m2(&host, b"saved-peer", &signer.verifying_key(), &m2).unwrap();
        assert_ne!(verified.shared_secret(), &[0; 32]);
        assert_eq!(verified.peer_ephemeral(), PublicKey::from(&StaticSecret::from([11;32])).as_bytes());
        assert_ne!(verified.verify_key(), &[0; 32]);
    }
    #[test] fn wrong_key_and_id_never_reach_host_signer() {
        let (host, signer, m2) = fixture(None, false, b"\0\0\0\0PV-Msg02");
        assert_bad(&host, &SigningKey::from_bytes(&[99;32]).verifying_key(), b"saved-peer", &m2);
        assert_bad(&host, &signer.verifying_key(), b"different-peer", &m2);
    }
    #[test] fn bad_tag_and_signature_never_reach_host_signer() {
        let (host, signer, mut m2) = fixture(None, false, b"\0\0\0\0PV-Msg02");
        *m2.last_mut().unwrap() ^= 1;
        assert_bad(&host, &signer.verifying_key(), b"saved-peer", &m2);
        let bad_inner = tlv(&[(1,b"saved-peer"),(10,&[0;64])]);
        let (host, signer, m2) = fixture(Some(bad_inner), false, b"\0\0\0\0PV-Msg02");
        assert_bad(&host, &signer.verifying_key(), b"saved-peer", &m2);
    }
    #[test] fn reversed_roles_and_wrong_nonce_fail() {
        for (reverse, nonce) in [(true,b"\0\0\0\0PV-Msg02"),(false,b"\0\0\0\0PV-Msg03")] {
            let (host, signer, m2) = fixture(None, reverse, nonce);
            assert_bad(&host, &signer.verifying_key(), b"saved-peer", &m2);
        }
    }
    #[test] fn malformed_outer_and_inner_are_rejected() {
        let (host, signer, m2) = fixture(None, false, b"\0\0\0\0PV-Msg02");
        for n in 0..m2.len() { assert_bad(&host,&signer.verifying_key(),b"saved-peer",&m2[..n]); }
        let mut duplicate=m2.clone(); duplicate.extend([6,1,2]);
        assert_bad(&host,&signer.verifying_key(),b"saved-peer",&duplicate);
        for inner in [tlv(&[(1,b"saved-peer"),(1,b"saved-peer"),(10,&[0;64])]),vec![1,200,1],tlv(&[(1,b"saved-peer"),(10,&[0;63])]), tlv(&[(1,b"saved-peer"),(10,&[0;64]),(255,&[0])])] {
            let (host, signer, m2)=fixture(Some(inner),false,b"\0\0\0\0PV-Msg02");
            assert_bad(&host,&signer.verifying_key(),b"saved-peer",&m2);
        }
    }
    #[test] fn low_order_reflection_and_weak_pinned_key_fail() {
        let (host, signer, m2) = fixture(None, false, b"\0\0\0\0PV-Msg02");
        for key in [[0;32], {let mut k=[0;32];k[0]=1;k}, *PublicKey::from(&host).as_bytes()] {
            let mut modified=m2.clone(); modified[5..37].copy_from_slice(&key);
            assert_bad(&host,&signer.verifying_key(),b"saved-peer",&modified);
        }
        let mut identity=[0;32];identity[0]=1;
        assert_bad(&host,&VerifyingKey::from_bytes(&identity).unwrap(),b"saved-peer",&m2);
    }
}
