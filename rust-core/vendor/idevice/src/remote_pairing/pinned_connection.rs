//! Separate self-refresh transport. No legacy pairing record or auto-pair path.
use super::{RemotePairingClient, RpPairingSocketProvider, pinned_record::PinnedPairingRecord, verified_peer};
use crate::IdeviceError;
use chacha20poly1305::{aead::Aead, ChaCha20Poly1305, KeyInit, Nonce};
use ed25519_dalek::{Signature, Signer};
use plist_macro::plist;
use x25519_dalek::{StaticSecret, PublicKey};
use rsa::rand_core::OsRng;

/// No Deref, legacy conversion, public constructor, or unverified state exists.
/// The record and transport never touch disk and failed attempts are discarded.
pub struct PinnedRemoteSession<R: RpPairingSocketProvider> {
    client: Option<SecretSessionClient<R>>,
}
// This guard follows the client even while a request future is cancelled.
// ChaCha20Poly1305 independently zeroizes its own keys on drop.
struct SecretSessionClient<R:RpPairingSocketProvider> { inner:RemotePairingClient<R> }
impl<R:RpPairingSocketProvider> Drop for SecretSessionClient<R> {
    fn drop(&mut self) { use zeroize::Zeroize; self.inner.encryption_key.zeroize(); }
}
fn rejected() -> IdeviceError {
    IdeviceError::UnexpectedResponse("Saved peer authentication failed; no automatic pairing or legacy fallback".into())
}
impl<R: RpPairingSocketProvider> PinnedRemoteSession<R> {
    pub async fn connect(transport: R, record: &PinnedPairingRecord) -> Result<Self,IdeviceError> {
        Self::connect_signing(transport,record,|message|record.host_key.sign(message)).await
    }
    // This is the actual production signing boundary, injectable only inside
    // this module's tests. Every rejection must happen before invoking signer.
    async fn connect_signing(transport:R,record:&PinnedPairingRecord,
        signer:impl FnOnce(&[u8])->Signature) -> Result<Self,IdeviceError> {
        let mut client=RemotePairingClient::new(transport,"Mirsa Self Refresh");
        client.attempt_pair_verify().await.map_err(|_|rejected())?;
        // New per attempt, never held in the persisted pairing record.
        let ephemeral=StaticSecret::random_from_rng(OsRng);
        let host_public=PublicKey::from(&ephemeral);
        let mut m1=vec![6,1,1,3,32];m1.extend_from_slice(host_public.as_bytes());
        client.send_pairing_data(plist!({"data":R::serialize_bytes(&m1),"kind":"verifyManualPairing","startNewSession":true})).await?;
        let m2=R::deserialize_bytes(client.receive_pairing_data().await?).ok_or_else(rejected)?;
        let verified=verified_peer::verify_m2(&ephemeral,record.peer_identifier.as_bytes(),&record.peer_key,&m2).map_err(|_|rejected())?;
        let mut message=Vec::with_capacity(64+record.host_identifier.len());
        message.extend_from_slice(host_public.as_bytes());
        message.extend_from_slice(record.host_identifier.as_bytes());
        message.extend_from_slice(verified.peer_ephemeral());
        let signature=signer(&message);
        let id=record.host_identifier.as_bytes();
        let mut inner=vec![1,id.len() as u8];inner.extend_from_slice(id);
        inner.extend([10,64]);inner.extend_from_slice(&signature.to_bytes());
        let cipher=ChaCha20Poly1305::new_from_slice(verified.verify_key()).map_err(|_|rejected())?;
        let encrypted=cipher.encrypt(Nonce::from_slice(b"\0\0\0\0PV-Msg03"),inner.as_slice()).map_err(|_|rejected())?;
        let mut m3=vec![6,1,3,5,encrypted.len() as u8];m3.extend(encrypted);
        client.send_pairing_data(plist!({"data":R::serialize_bytes(&m3),"kind":"verifyManualPairing","startNewSession":false})).await?;
        let m4=R::deserialize_bytes(client.receive_pairing_data().await?).ok_or_else(rejected)?;
        // Strict final acknowledgement: do not promote partial or failed state.
        if m4 != [6,1,4] {return Err(rejected());}
        client.encryption_key=verified.shared_secret().to_vec();
        let (cc,sc)=RemotePairingClient::<R>::derive_main_ciphers(verified.shared_secret());
        client.client_cipher=cc;client.server_cipher=sc;
        Ok(Self{client:Some(SecretSessionClient{inner:client})})
    }
    /// Post-authenticated RPC only; no pairing, validation or file APIs exposed.
    pub async fn request(&mut self,request:plist::Value)->Result<plist::Value,IdeviceError> {
        // Poison before the first await. On error OR cancellation the guard is
        // dropped and no second request can reuse the partially used nonce.
        let mut client=self.client.take().ok_or_else(rejected)?;
        let result=client.inner.send_receive_encrypted_request(request).await;
        if result.is_ok() {self.client=Some(client);}
        result
    }
    /// TLS-PSK is raw contributory X25519, never the M2/M3 verification key.
    pub fn tunnel_psk(&self)->Result<&[u8],IdeviceError> {self.client.as_ref().map(|c|c.inner.encryption_key.as_slice()).ok_or_else(rejected)}
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{pin::Pin, sync::{Arc,Mutex}, cell::Cell};
    use serde::Serialize;
    use ed25519_dalek::SigningKey;
    use hkdf::Hkdf;
    use sha2::Sha512;
    use plist::Value;
    use plist_macro::PlistExt;
    #[derive(Debug)] struct State { mode:u8, read:usize, writes:usize, host:[u8;32], verified_m3:bool, rpc_writes:usize, rpc_reads:usize, rpc_plain:Vec<Vec<u8>> }
    #[derive(Debug)] struct Socket(Arc<Mutex<State>>);
    fn tlv(fields:&[(u8,&[u8])])->Vec<u8> {
        let mut out=Vec::new();for(k,v)in fields{out.extend([*k,v.len() as u8]);out.extend_from_slice(v);}out
    }
    fn m2(s:&State)->Vec<u8> {
        let peer=StaticSecret::from([11;32]);let pp=PublicKey::from(&peer);
        let host=PublicKey::from(s.host);let shared=peer.diffie_hellman(&host);
        let mut key=[0;32];Hkdf::<Sha512>::new(Some(b"Pair-Verify-Encrypt-Salt"),shared.as_bytes()).expand(b"Pair-Verify-Encrypt-Info",&mut key).unwrap();
        let id=if s.mode==2{b"wrong-peer".as_slice()}else{b"saved-peer".as_slice()};
        let mut message=Vec::new();
        message.extend_from_slice(if s.mode==9 {host.as_bytes()}else{pp.as_bytes()});message.extend_from_slice(id);
        message.extend_from_slice(if s.mode==9 {pp.as_bytes()}else{host.as_bytes()});
        let signer=SigningKey::from_bytes(&[if s.mode==1{99}else{13};32]);
        let mut signature=signer.sign(&message).to_bytes();if s.mode==4{signature[0]^=1;}
        let inner=tlv(&[(1,id),(10,&signature)]);
        let nonce=if s.mode==10{b"\0\0\0\0PV-Msg03"}else{b"\0\0\0\0PV-Msg02"};
        let mut encrypted=ChaCha20Poly1305::new_from_slice(&key).unwrap().encrypt(Nonce::from_slice(nonce),inner.as_slice()).unwrap();
        if s.mode==3{encrypted[0]^=1;}
        let public=if s.mode==5{s.host}else if s.mode==6{[0;32]}else{*pp.as_bytes()};
        let mut out=tlv(&[(6,&[2]),(3,&public),(5,&encrypted)]);
        if s.mode==7{out.pop();}if s.mode==8{out.extend([6,1,2]);}out
    }
    impl RpPairingSocketProvider for Socket {
        fn send_plain(&mut self,value:impl Serialize,_:usize)->Pin<Box<dyn Future<Output=Result<(),IdeviceError>>+Send+'_>> {
            let value=plist::to_value(&value).unwrap();
            let mut s=self.0.lock().unwrap();s.writes+=1;
            if s.writes>1 {
                let payload=value.get_by("event").and_then(|v|v.get_by("_0")).and_then(|v|v.get_by("pairingData")).and_then(|v|v.get_by("_0")).unwrap();
                assert_eq!(payload.get_by("kind").and_then(Value::as_string),Some("verifyManualPairing"));
                let bytes=payload.get_by("data").and_then(Value::as_data).unwrap();
                if s.writes==2 {s.host.copy_from_slice(&bytes[5..37]);}
                else {
                    assert_eq!(&bytes[..3],&[6,1,3]);
                    let peer=StaticSecret::from([11;32]);let hp=PublicKey::from(s.host);let shared=peer.diffie_hellman(&hp);
                    let mut key=[0;32];Hkdf::<Sha512>::new(Some(b"Pair-Verify-Encrypt-Salt"),shared.as_bytes()).expand(b"Pair-Verify-Encrypt-Info",&mut key).unwrap();
                    let plain=ChaCha20Poly1305::new_from_slice(&key).unwrap().decrypt(Nonce::from_slice(b"\0\0\0\0PV-Msg03"),&bytes[5..]).unwrap();
                    let idlen=plain[1] as usize;let id=&plain[2..2+idlen];assert_eq!(id,b"saved-host");
                    let signature=Signature::from_slice(&plain[4+idlen..]).unwrap();
                    let mut message=s.host.to_vec();message.extend_from_slice(id);message.extend_from_slice(PublicKey::from(&peer).as_bytes());
                    SigningKey::from_bytes(&[17;32]).verifying_key().verify_strict(&message,&signature).unwrap();
                    s.verified_m3=true;
                }
            }
            Box::pin(async{Ok(())})
        }
        fn send_encrypted(&mut self,ciphertext:Vec<u8>,_:usize)->Pin<Box<dyn Future<Output=Result<(),IdeviceError>>+Send+'_>> {
            let mut s=self.0.lock().unwrap();
            let shared=StaticSecret::from([11;32]).diffie_hellman(&PublicKey::from(s.host));
            let mut key=[0;32];Hkdf::<Sha512>::new(None,shared.as_bytes()).expand(b"ClientEncrypt-main",&mut key).unwrap();
            let mut nonce=[0;12];nonce[..8].copy_from_slice(&(s.rpc_writes as u64).to_le_bytes());
            let plain=ChaCha20Poly1305::new_from_slice(&key).unwrap().decrypt(Nonce::from_slice(&nonce),ciphertext.as_slice()).unwrap();
            s.rpc_plain.push(plain);s.rpc_writes+=1;
            let error=s.mode==12;
            Box::pin(async move{if error{Err(rejected())}else{Ok(())}})
        }
        fn recv_plain<'a>(&'a mut self)->Pin<Box<dyn Future<Output=Result<Value,IdeviceError>>+Send+'a>> {
            let mut s=self.0.lock().unwrap();s.read+=1;
            let value=match s.read {
                1=>plist!({"response":{"_1":{"handshake":{"_0":{}}}}}),
                2=>plist!({"event":{"_0":{"pairingData":{"_0":{"data":Value::Data(m2(&s))}}}}}),
                3=>plist!({"event":{"_0":{"pairingData":{"_0":{"data":Value::Data(if s.mode==11 {vec![6,1,3]}else{vec![6,1,4]})}}}}}),
                _=>{
                    if s.mode==13 {return Box::pin(async{Err(rejected())});}
                    if s.mode==15 {return Box::pin(std::future::pending());}
                    let shared=StaticSecret::from([11;32]).diffie_hellman(&PublicKey::from(s.host));
                    let mut key=[0;32];Hkdf::<Sha512>::new(None,shared.as_bytes()).expand(b"ServerEncrypt-main",&mut key).unwrap();
                    let mut nonce=[0;12];nonce[..8].copy_from_slice(&(s.rpc_reads as u64).to_le_bytes());s.rpc_reads+=1;
                    let plain=serde_json::to_vec(&serde_json::json!({"response":{"_1":{"ok":true}}})).unwrap();
                    let mut encrypted=ChaCha20Poly1305::new_from_slice(&key).unwrap().encrypt(Nonce::from_slice(&nonce),plain.as_slice()).unwrap();
                    if s.mode==14 {encrypted[0]^=1;}
                    plist!({"message":{"streamEncrypted":{"_0":Value::Data(encrypted)}}})
                },
            };
            Box::pin(async move{Ok(value)})
        }
        fn serialize_bytes(b:&[u8])->Value {Value::Data(b.into())}
        fn deserialize_bytes(v:Value)->Option<Vec<u8>> {v.into_data()}
    }
    fn record()->PinnedPairingRecord {
        let host=SigningKey::from_bytes(&[17;32]);let peer=SigningKey::from_bytes(&[13;32]);let mut d=plist::Dictionary::new();
        for(k,v)in[("private_key",vec![17;32]),("public_key",host.verifying_key().as_bytes().to_vec()),("alt_irk",vec![0;16]),("peer_public_key",peer.verifying_key().as_bytes().to_vec())]{d.insert(k.into(),Value::Data(v));}
        for(k,v)in[("identifier","saved-host"),("peer_identifier","saved-peer"),("peer_udid","authenticated-device")]{d.insert(k.into(),Value::String(v.into()));}
        let mut b=Vec::new();Value::Dictionary(d).to_writer_xml(&mut b).unwrap();PinnedPairingRecord::from_import_bytes(&b).unwrap()
    }
    fn socket(mode:u8)->(Socket,Arc<Mutex<State>>) {
        let state=Arc::new(Mutex::new(State{mode,read:0,writes:0,host:[0;32],verified_m3:false,rpc_writes:0,rpc_reads:0,rpc_plain:Vec::new()}));(Socket(state.clone()),state)
    }
    #[tokio::test] async fn malformed_peer_never_invokes_actual_host_signing_boundary() {
        let record=record();
        for mode in 1..=10 {
            let (socket,state)=socket(mode);let calls=Cell::new(0);
            let result=PinnedRemoteSession::connect_signing(socket,&record,|message|{calls.set(calls.get()+1);record.host_key.sign(message)}).await;
            assert!(result.is_err(),"mode {mode}");assert_eq!(calls.get(),0,"mode {mode}");
            let s=state.lock().unwrap();assert_eq!(s.writes,2);assert!(!s.verified_m3);
        }
    }
    #[tokio::test] async fn valid_exchange_signs_once_binds_raw_psk_and_new_ephemeral_each_attempt() {
        let record=record();let mut previous=None;
        for _ in 0..2 {
            let (socket,state)=socket(0);let calls=Cell::new(0);
            let session=PinnedRemoteSession::connect_signing(socket,&record,|message|{calls.set(calls.get()+1);record.host_key.sign(message)}).await.unwrap();
            let s=state.lock().unwrap();assert!(s.verified_m3);assert_eq!(s.writes,3);assert_eq!(calls.get(),1);
            let shared=StaticSecret::from([11;32]).diffie_hellman(&PublicKey::from(s.host));assert_eq!(session.tunnel_psk().unwrap(),shared.as_bytes());
            if let Some(prev)=previous{assert_ne!(prev,s.host);}previous=Some(s.host);
        }
    }
    #[tokio::test] async fn bad_final_ack_does_not_create_session() {
        let record=record();let(socket,_)=socket(11);
        assert!(PinnedRemoteSession::connect(socket,&record).await.is_err());
    }
    #[tokio::test] async fn rpc_errors_and_cancellation_poison_before_second_write() {
        let record=record();
        for mode in [12,13,14,15] {
            let(socket,state)=socket(mode);let mut session=PinnedRemoteSession::connect(socket,&record).await.unwrap();
            if mode==15 {
                assert!(tokio::time::timeout(std::time::Duration::from_millis(1),session.request(Value::String("first".into()))).await.is_err());
            } else {assert!(session.request(Value::String("first".into())).await.is_err());}
            assert_eq!(state.lock().unwrap().rpc_writes,1);
            assert!(session.request(Value::String("second different payload".into())).await.is_err());
            assert_eq!(state.lock().unwrap().rpc_writes,1);
            assert!(session.tunnel_psk().is_err());
        }
    }
    #[tokio::test] async fn sequential_rpc_uses_independently_verified_role_keys_and_nonces_zero_one() {
        let record=record();let(socket,state)=socket(0);let mut session=PinnedRemoteSession::connect(socket,&record).await.unwrap();
        assert!(session.request(Value::String("first".into())).await.is_ok());
        assert!(session.request(Value::String("second".into())).await.is_ok());
        let s=state.lock().unwrap();assert_eq!(s.rpc_writes,2);assert_eq!(s.rpc_reads,2);assert_ne!(s.rpc_plain[0],s.rpc_plain[1]);
    }

}
