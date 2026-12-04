//! Strict memory-only record for self-refresh. Never converts to legacy records.
use crate::IdeviceError;
use ed25519_dalek::{SigningKey, VerifyingKey};
use plist::Value;
use serde::de::{self, Deserialize, Deserializer, Visitor, MapAccess};
use std::fmt;

/// Structural validation is NOT trust-on-first-use authorization. The caller
/// must only activate an imported record after the independently compared,
/// complete handoff transcript and authenticated producer pairing provenance.
/// Deliberately no Debug, Serialize, file reader, default, or legacy conversion.
pub struct PinnedPairingRecord {
    pub(super) host_key: SigningKey,
    pub(super) host_identifier: String,
    pub(super) peer_key: VerifyingKey,
    pub(super) peer_identifier: String,
    peer_udid: String,
}
fn invalid() -> IdeviceError {
    IdeviceError::UnexpectedResponse("Pinned pairing is missing or invalid; explicit authenticated setup is required".into())
}
fn identifier(s: &str, max: usize) -> bool {
    !s.is_empty() && s.len() <= max && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
}
// Scalar deserialization rejects nested containers before descending into them.
struct Scalar(Value);
impl<'de> Deserialize<'de> for Scalar {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        struct S;
        impl<'de> Visitor<'de> for S {
            type Value=Scalar;
            fn expecting(&self,f:&mut fmt::Formatter)->fmt::Result {f.write_str("flat string or data")}
            fn visit_str<E:de::Error>(self,v:&str)->Result<Scalar,E> {Ok(Scalar(Value::String(v.into())))}
            fn visit_string<E:de::Error>(self,v:String)->Result<Scalar,E> {Ok(Scalar(Value::String(v)))}
            fn visit_bytes<E:de::Error>(self,v:&[u8])->Result<Scalar,E> {Ok(Scalar(Value::Data(v.into())))}
            fn visit_byte_buf<E:de::Error>(self,v:Vec<u8>)->Result<Scalar,E> {Ok(Scalar(Value::Data(v)))}
        }
        d.deserialize_any(S)
    }
}
struct FlatRecord(plist::Dictionary);
impl<'de> Deserialize<'de> for FlatRecord {
    fn deserialize<D: Deserializer<'de>>(d:D)->Result<Self,D::Error> {
        struct F;
        impl<'de> Visitor<'de> for F {
            type Value=FlatRecord;
            fn expecting(&self,f:&mut fmt::Formatter)->fmt::Result {f.write_str("strict pairing dictionary")}
            fn visit_map<M:MapAccess<'de>>(self,mut map:M)->Result<FlatRecord,M::Error> {
                let allowed=["public_key","private_key","identifier","alt_irk","peer_identifier",
                    "peer_public_key","peer_udid","peer_alt_irk","peer_name","peer_model"];
                let mut out=plist::Dictionary::new();
                while let Some(key)=map.next_key::<String>()? {
                    if !allowed.contains(&key.as_str()) || out.contains_key(&key) {return Err(de::Error::custom("unknown or duplicate pairing field"));}
                    let Scalar(value)=map.next_value::<Scalar>()?;
                    out.insert(key,value);
                }
                Ok(FlatRecord(out))
            }
        }
        d.deserialize_map(F)
    }
}
impl PinnedPairingRecord {
    /// Parse bounded flat producer plist bytes in memory. Duplicate/unknown
    /// fields reject before dictionary materialization can hide duplicates.
    pub fn from_import_bytes(bytes: &[u8]) -> Result<Self, IdeviceError> {
        if bytes.is_empty() || bytes.len() > 65536 { return Err(invalid()); }
        let FlatRecord(d)=plist::from_bytes(bytes).map_err(|_|invalid())?;
        let text=|k: &str| d.get(k).and_then(Value::as_string).ok_or_else(invalid);
        let data=|k: &str| d.get(k).and_then(Value::as_data).ok_or_else(invalid);
        let seed: [u8;32]=data("private_key")?.try_into().map_err(|_|invalid())?;
        let host_key=SigningKey::from_bytes(&seed);
        if data("public_key")? != host_key.verifying_key().as_bytes() { return Err(invalid()); }
        if data("alt_irk")?.len()!=16 { return Err(invalid()); }
        let host_identifier=text("identifier")?.to_owned();
        let peer_identifier=text("peer_identifier")?.to_owned();
        let peer_udid=text("peer_udid")?.to_owned();
        if !identifier(&host_identifier,128) || !identifier(&peer_identifier,128) || !identifier(&peer_udid,128) { return Err(invalid()); }
        let peer_bytes: [u8;32]=data("peer_public_key")?.try_into().map_err(|_|invalid())?;
        let peer_key=VerifyingKey::from_bytes(&peer_bytes).map_err(|_|invalid())?;
        if peer_key.is_weak() || peer_key == host_key.verifying_key() { return Err(invalid()); }
        if let Some(v)=d.get("peer_alt_irk") { if v.as_data().is_none_or(|b| b.len()!=16) { return Err(invalid()); } }
        for k in ["peer_name","peer_model"] {
            if let Some(v)=d.get(k) { if v.as_string().is_none_or(|s| s.len()>256 || s.contains('\0')) { return Err(invalid()); } }
        }
        Ok(Self {host_key, host_identifier, peer_key, peer_identifier, peer_udid})
    }
    /// Compare only against UniqueDeviceID read inside the peer-authenticated
    /// tunnel, never vendorIdentifier, mDNS, plist metadata or a cached claim.
    pub fn matches_authenticated_udid(&self, actual: &str) -> bool { self.peer_udid == actual }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn record() -> plist::Dictionary {
        let host=SigningKey::from_bytes(&[17;32]);
        let peer=SigningKey::from_bytes(&[19;32]);
        let mut d=plist::Dictionary::new();
        for (k,v) in [("private_key",vec![17;32]),("public_key",host.verifying_key().as_bytes().to_vec()),
            ("alt_irk",vec![3;16]),("peer_public_key",peer.verifying_key().as_bytes().to_vec())] {d.insert(k.into(),Value::Data(v));}
        for (k,v) in [("identifier","host-uuid"),("peer_identifier","peer-uuid"),("peer_udid","00008120-DEADBEEF00000000")] {d.insert(k.into(),Value::String(v.into()));}
        d
    }
    fn bytes(d: plist::Dictionary)->Vec<u8> {let mut b=Vec::new();Value::Dictionary(d).to_writer_xml(&mut b).unwrap();b}
    #[test] fn strict_roundtrip_preserves_peer_binding() {
        let record=PinnedPairingRecord::from_import_bytes(&bytes(record())).unwrap();
        assert!(record.matches_authenticated_udid("00008120-DEADBEEF00000000"));
        assert!(!record.matches_authenticated_udid("different-device"));
    }
    #[test] fn absent_or_wrong_type_peer_fields_reject() {
        for key in ["peer_public_key","peer_identifier","peer_udid"] {
            let mut d=record();d.remove(key);assert!(PinnedPairingRecord::from_import_bytes(&bytes(d)).is_err());
            let mut d=record();d.insert(key.into(),Value::Boolean(true));assert!(PinnedPairingRecord::from_import_bytes(&bytes(d)).is_err());
        }
    }
    #[test] fn host_key_mismatch_unknown_and_weak_peer_reject() {
        for (key,value) in [("public_key",Value::Data(vec![0;32])),("session",Value::String("not accepted".into())),
            ("peer_public_key",Value::Data({let mut b=vec![0;32];b[0]=1;b})),("alt_irk",Value::Data(vec![0;15]))] {
            let mut d=record();d.insert(key.into(),value);assert!(PinnedPairingRecord::from_import_bytes(&bytes(d)).is_err());
        }
    }
    #[test] fn duplicate_nested_truncated_and_oversize_reject() {
        let raw=String::from_utf8(bytes(record())).unwrap();
        let duplicate=raw.replace("</dict>","<key>peer_identifier</key><string>replacement</string></dict>");
        assert!(PinnedPairingRecord::from_import_bytes(duplicate.as_bytes()).is_err());
        let mut d=record();d.insert("peer_name".into(),Value::Array(vec![]));assert!(PinnedPairingRecord::from_import_bytes(&bytes(d)).is_err());
        assert!(PinnedPairingRecord::from_import_bytes(&vec![0;65537]).is_err());
        assert!(PinnedPairingRecord::from_import_bytes(&raw.as_bytes()[..raw.len()/2]).is_err());
    }
}
