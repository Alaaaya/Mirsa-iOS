//! Authenticated peer identity. No TOFU, mDNS trust, or legacy fallback.
use super::{tlv::{PairingDataComponentType as T, TLV8Entry}, RpPairingFile};
use crate::IdeviceError;
use ed25519_dalek::{Signature, VerifyingKey};
use hkdf::Hkdf;
use sha2::Sha512;

pub(super) fn reject() -> IdeviceError {
    IdeviceError::UnexpectedResponse("peer identity authentication failed".into())
}
pub(super) fn field(entries: &[TLV8Entry], kind: T) -> Result<Vec<u8>, IdeviceError> {
    // TLV8 continuation is valid ONLY after a full 255-byte preceding fragment.
    let mut data = Vec::new();
    let mut last_index = None;
    let mut last_len = 0;
    for (i, entry) in entries.iter().enumerate().filter(|(_, e)| e.tlv_type == kind) {
        if last_index.is_some() && (last_index != Some(i - 1) || last_len != 255) {
            return Err(reject());
        }
        data.extend_from_slice(&entry.data);
        last_index = Some(i);
        last_len = entry.data.len();
    }
    if data.is_empty() { return Err(reject()); }
    Ok(data)
}
pub(super) fn state(entries: &[TLV8Entry], expected: u8) -> Result<(), IdeviceError> {
    if entries.iter().any(|e| e.tlv_type == T::ErrorResponse)
        || field(entries, T::State)? != [expected] { return Err(reject()); }
    Ok(())
}
pub(super) fn pin(record: &RpPairingFile) -> Result<(VerifyingKey, &str), IdeviceError> {
    match (&record.peer_public_key, record.peer_identifier.as_deref()) {
        (Some(k), Some(id)) if !k.is_weak() && !id.is_empty() => Ok((*k, id)),
        _ => Err(reject()),
    }
}
pub(super) fn setup_identity(entries: &[TLV8Entry], secret: &[u8], controller: bool)
    -> Result<(VerifyingKey, String), IdeviceError>
{
    let id = field(entries, T::Identifier)?;
    if id.len() > 1024 { return Err(reject()); }
    let key_bytes: [u8;32] = field(entries, T::PublicKey)?.try_into().map_err(|_| reject())?;
    let key = VerifyingKey::from_bytes(&key_bytes).map_err(|_| reject())?;
    if key.is_weak() { return Err(reject()); }
    let signature = Signature::from_slice(&field(entries, T::Signature)?).map_err(|_| reject())?;
    let (salt, info): (&[u8], &[u8]) = if controller {
        (b"Pair-Setup-Controller-Sign-Salt", b"Pair-Setup-Controller-Sign-Info")
    } else {
        (b"Pair-Setup-Accessory-Sign-Salt", b"Pair-Setup-Accessory-Sign-Info")
    };
    let mut x = [0;32];
    Hkdf::<Sha512>::new(Some(salt), secret).expand(info, &mut x).map_err(|_| reject())?;
    let message = [x.as_slice(), id.as_slice(), key_bytes.as_slice()].concat();
    key.verify_strict(&message, &signature).map_err(|_| reject())?;
    Ok((key, String::from_utf8(id).map_err(|_| reject())?))
}
pub(super) fn verify_identity(entries: &[TLV8Entry], record: &RpPairingFile,
    responder_ephemeral: &[u8;32], initiator_ephemeral: &[u8;32]) -> Result<(), IdeviceError>
{
    let (key, expected_id) = pin(record)?;
    let id = field(entries, T::Identifier)?;
    if id != expected_id.as_bytes() { return Err(reject()); }
    let signature = Signature::from_slice(&field(entries, T::Signature)?).map_err(|_| reject())?;
    let transcript = [responder_ephemeral.as_slice(), id.as_slice(), initiator_ephemeral.as_slice()].concat();
    key.verify_strict(&transcript, &signature).map_err(|_| reject())
}
