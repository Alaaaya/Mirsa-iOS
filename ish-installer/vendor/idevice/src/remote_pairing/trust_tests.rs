use super::*;
use super::tlv::{PairingDataComponentType as T, TLV8Entry as E};
use std::{sync::{Arc,Mutex},collections::VecDeque};
fn entry(t:T,d:Vec<u8>)->E { E{tlv_type:t,data:d} }
fn identity(key:&ed25519_dalek::SigningKey,id:&str,msg:Vec<u8>)->Vec<E>{
    vec![entry(T::Identifier,id.as_bytes().to_vec()),entry(T::PublicKey,key.verifying_key().to_bytes().to_vec()),entry(T::Signature,key.sign(&msg).to_bytes().to_vec())]
}
fn pinned()->(RpPairingFile,ed25519_dalek::SigningKey){
    let mut r=RpPairingFile::generate("client"); let peer=RpPairingFile::generate("peer");
    r.peer_public_key=Some(peer.e_public_key);r.peer_identifier=Some("phone".into());(r,peer.e_private_key)
}
#[test] fn verify_transcript_identity_key_and_signature_are_all_bound(){
    let (r,key)=pinned(); let p=[4;32];let c=[5;32];let msg=[p.as_slice(),b"phone",c.as_slice()].concat();
    let mut es=identity(&key,"phone",msg);
    assert!(trust::verify_identity(&es,&r,&p,&c).is_ok());
    assert!(trust::verify_identity(&es,&r,&c,&p).is_err());
    es[0].data=b"other".to_vec();assert!(trust::verify_identity(&es,&r,&p,&c).is_err());es[0].data=b"phone".to_vec();
    let mut wrong=r.clone();wrong.peer_public_key=Some(RpPairingFile::generate("wrong").e_public_key);
    assert!(trust::verify_identity(&es,&wrong,&p,&c).is_err());
    es[2].data[0]^=1;assert!(trust::verify_identity(&es,&r,&p,&c).is_err());
    es.pop();assert!(trust::verify_identity(&es,&r,&p,&c).is_err());
}
#[test] fn setup_identity_is_srp_secret_and_role_bound(){
    let key=RpPairingFile::generate("peer").e_private_key;let secret=[8;64];
    let mut x=[0;32];Hkdf::<Sha512>::new(Some(b"Pair-Setup-Controller-Sign-Salt"),&secret).expand(b"Pair-Setup-Controller-Sign-Info",&mut x).unwrap();
    let msg=[x.as_slice(),b"phone",key.verifying_key().as_bytes().as_slice()].concat();
    let mut es=identity(&key,"phone",msg);
    let (k,id)=trust::setup_identity(&es,&secret,true).unwrap();assert_eq!(id,"phone");assert_eq!(k,key.verifying_key());
    assert!(trust::setup_identity(&es,&secret,false).is_err());
    assert!(trust::setup_identity(&es,&[9;64],true).is_err());
    es[2].data.truncate(63);assert!(trust::setup_identity(&es,&secret,true).is_err());
    es.pop();assert!(trust::setup_identity(&es,&secret,true).is_err());
}
#[test] fn malformed_duplicates_truncation_and_states_fail_closed(){
    assert!(tlv::deserialize_tlv8(&[6]).is_err());
    assert!(tlv::deserialize_tlv8(&[6,2,1]).is_err());
    assert!(trust::field(&[entry(T::Identifier,b"a".to_vec()),entry(T::Identifier,b"b".to_vec())],T::Identifier).is_err());
    for es in [vec![],vec![entry(T::State,vec![2,4])],vec![entry(T::State,vec![4])],vec![entry(T::State,vec![2]),entry(T::ErrorResponse,vec![0])],vec![entry(T::State,vec![2]),entry(T::State,vec![2])]]{
        assert!(trust::state(&es,2).is_err());
    }
}
#[derive(Debug)] struct Script { sent:Arc<Mutex<Vec<plist::Value>>>, incoming:VecDeque<plist::Value> }
impl RpPairingSocketProvider for Script {
    fn send_plain(&mut self,value:impl serde::Serialize,_:usize)->std::pin::Pin<Box<dyn Future<Output=Result<(),IdeviceError>>+Send+'_>>{
        let value=plist::to_value(&value).unwrap();self.sent.lock().unwrap().push(value);Box::pin(async{Ok(())})
    }
    fn send_encrypted(&mut self,_:Vec<u8>,_:usize)->std::pin::Pin<Box<dyn Future<Output=Result<(),IdeviceError>>+Send+'_>>{
        panic!("no tunnel traffic before verification")
    }
    fn recv_plain<'a>(&'a mut self)->std::pin::Pin<Box<dyn Future<Output=Result<plist::Value,IdeviceError>>+Send+'a>>{
        let v=self.incoming.pop_front();Box::pin(async move { v.ok_or_else(trust::reject) })
    }
    fn serialize_bytes(b:&[u8])->plist::Value{plist::Value::Data(b.to_vec())}
    fn deserialize_bytes(v:plist::Value)->Option<Vec<u8>>{v.into_data()}
}
#[tokio::test]
async fn legacy_missing_pin_sends_no_pairing_bytes(){
    let sent=Arc::new(Mutex::new(vec![]));let socket=Script{sent:sent.clone(),incoming:VecDeque::new()};
    let mut client=RemotePairingClient::new(socket,"fixture");let mut r=RpPairingFile::generate("legacy");
    assert!(client.validate_pairing(&mut r).await.is_err());assert!(sent.lock().unwrap().is_empty());
}
/// Stateful mock derives M2 from the REAL M1 ephemeral sent by the client.
struct VerifyPeer {
    sent:Arc<Mutex<Vec<plist::Value>>>, peer:ed25519_dalek::SigningKey,
    client_pub:Option<[u8;32]>, step:u8, fault:u8, cipher:Option<ChaCha20Poly1305>,
    shared:Option<Vec<u8>>, responder_pub:Option<[u8;32]>, client_signing:ed25519_dalek::VerifyingKey, client_id:String,
}
impl std::fmt::Debug for VerifyPeer { fn fmt(&self,f:&mut std::fmt::Formatter)->std::fmt::Result {f.write_str("VerifyPeer")} }
impl RpPairingSocketProvider for VerifyPeer {
    fn send_plain(&mut self,value:impl serde::Serialize,_:usize)->std::pin::Pin<Box<dyn Future<Output=Result<(),IdeviceError>>+Send+'_>>{
        let v=plist::to_value(&value).unwrap();
        // send_pairing_data nests event._0.pairingData._0.data
        let data=v.get_by("event").unwrap().get_by("_0").unwrap().get_by("pairingData").unwrap().get_by("_0").unwrap().get_by("data").unwrap().as_data().unwrap();
        let entries=tlv::deserialize_tlv8(data).unwrap();
        if self.step==0 { self.client_pub=Some(trust::field(&entries,T::PublicKey).unwrap().try_into().unwrap()); }
        else {
            let enc=trust::field(&entries,T::EncryptedData).unwrap();
            let plain=self.cipher.as_ref().unwrap().decrypt(Nonce::from_slice(b"\0\0\0\0PV-Msg03"),enc.as_slice()).unwrap();
            let es=tlv::deserialize_tlv8(&plain).unwrap();assert_eq!(trust::field(&es,T::Identifier).unwrap(),self.client_id.as_bytes());
            let msg=[self.client_pub.as_ref().unwrap().as_slice(),self.client_id.as_bytes(),self.responder_pub.as_ref().unwrap().as_slice()].concat();
            let sig=Signature::from_slice(&trust::field(&es,T::Signature).unwrap()).unwrap();
            self.client_signing.verify_strict(&msg,&sig).unwrap();
        }
        self.sent.lock().unwrap().push(v);Box::pin(async{Ok(())})
    }
    fn send_encrypted(&mut self,_:Vec<u8>,_:usize)->std::pin::Pin<Box<dyn Future<Output=Result<(),IdeviceError>>+Send+'_>>{panic!("unexpected tunnel")}
    fn recv_plain<'a>(&'a mut self)->std::pin::Pin<Box<dyn Future<Output=Result<plist::Value,IdeviceError>>+Send+'a>>{
        let bytes=if self.step==0{
            let secret=EphemeralSecret::random_from_rng(&mut rand::rng());let pubkey=X25519PublicKey::from(&secret);
            let shared=secret.diffie_hellman(&X25519PublicKey::from(self.client_pub.unwrap()));
            let mut k=[0;32];Hkdf::<Sha512>::new(Some(b"Pair-Verify-Encrypt-Salt"),shared.as_bytes()).expand(b"Pair-Verify-Encrypt-Info",&mut k).unwrap();
            let cipher=ChaCha20Poly1305::new(Key::from_slice(&k));
            let msg=[pubkey.as_bytes().as_slice(),b"phone",self.client_pub.as_ref().unwrap().as_slice()].concat();
            let mut es=identity(&self.peer,"phone",msg);
            if self.fault==1 { es[2].data[0]^=1; } if self.fault==2 {es.pop();} if self.fault==3 {es[0].data=b"other".to_vec();}
            let enc=cipher.encrypt(Nonce::from_slice(b"\0\0\0\0PV-Msg02"),tlv::serialize_tlv8(&es).as_slice()).unwrap();
            self.cipher=Some(cipher);self.shared=Some(shared.as_bytes().to_vec());self.responder_pub=Some(pubkey.to_bytes());
            let p=if self.fault==4{vec![0;32]}else{pubkey.to_bytes().to_vec()};
            tlv::serialize_tlv8(&[entry(T::State,vec![if self.fault==5 {3}else{2}]),entry(T::PublicKey,p),entry(T::EncryptedData,enc)])
        }else {tlv::serialize_tlv8(&[entry(T::State,vec![if self.fault==6{3}else{4}])])};
        self.step+=1;
        let v=plist!({"event":{"_0":{"pairingData":{"_0":{"data":plist::Value::Data(bytes)}}}}});
        Box::pin(async move{Ok(v)})
    }
    fn serialize_bytes(b:&[u8])->plist::Value{plist::Value::Data(b.to_vec())}
    fn deserialize_bytes(v:plist::Value)->Option<Vec<u8>>{v.into_data()}
}
#[tokio::test]
async fn full_pair_verify_good_bad_missing_signature_zero_dh_and_wrong_states(){
    for fault in 0..=7 {
        let (mut r,key)=pinned();if fault==7{r.peer_public_key=Some(RpPairingFile::generate("wrong").e_public_key);}
        let sent=Arc::new(Mutex::new(vec![]));
        let peer=VerifyPeer{sent:sent.clone(),peer:key,client_pub:None,step:0,fault,cipher:None,shared:None,responder_pub:None,client_signing:r.e_public_key,client_id:r.identifier.clone()};
        let mut c=RemotePairingClient::new(peer,"fixture");let before=r.to_bytes();
        let result=c.validate_pairing(&mut r).await;assert_eq!(result.is_ok(),fault==0,"fault={fault}");
        assert_eq!(r.to_bytes(),before);
        if fault!=0 {assert!(c.send_receive_encrypted_request(plist::Value::Data(vec![1,2,3])).await.is_err());}
        assert_eq!(sent.lock().unwrap().len(),if fault==0||fault==6{2}else{1},"fault={fault}");
        if fault!=0 {assert_eq!(c.encryption_key(),[0;32]);}
        else {assert_ne!(c.encryption_key(),[0;32]);}
    }
}
#[tokio::test]
async fn full_srp_m5_m6_captures_mutually_verified_pins(){
    use tokio::net::{TcpStream,TcpListener};
    let l=TcpListener::bind("127.0.0.1:0").await.unwrap();let addr=l.local_addr().unwrap();
    let server=async{
        let (s,_)=l.accept().await.unwrap();let mut r=RpPairingFile::generate("accessory");
        let mut h=PairableHost::new(RpPairingSocket::new_device(s),PairableHostInfo::generate("accessory","fixture")).with_setup_pin("123456".into()).unwrap();
        let p=h.accept(&mut r, |_|async{}).await.unwrap();assert_eq!(r.peer_identifier.as_deref(),Some(p.account_id.as_str()));r
    };
    let controller=async{
        let s=TcpStream::connect(addr).await.unwrap();let mut socket=RpPairingSocket::new(s);
        socket.send_plain(plist!({"request":{"_0":{"handshake":{"_0":{"hostOptions":{"attemptPairVerify":false},"wireProtocolVersion":26}}}}}),0).await.unwrap();
        socket.recv_plain().await.unwrap();
        let mut c=RemotePairingClient::new(socket,"controller");let mut r=RpPairingFile::generate("controller");
        c.pair(&mut r,||async{"123456".into()}).await.unwrap();r
    };
    let (s,c)=tokio::join!(server,controller);
    assert_eq!(s.peer_public_key,Some(c.e_public_key));assert_eq!(c.peer_public_key,Some(s.e_public_key));
    assert_eq!(s.peer_identifier.as_deref(),Some(c.identifier.as_str()));
    assert_eq!(c.peer_identifier.as_deref(),Some(s.identifier.as_str()));
}

#[tokio::test]
async fn invalid_frame_magic_and_zero_length_are_rejected_before_json(){
    use tokio::{io::AsyncWriteExt,net::{TcpListener,TcpStream}};
    for header in [b"BADC0DE!\0\x02".to_vec(),[RPPAIRING_MAGIC,&[0,0]].concat()]{
        let l=TcpListener::bind("127.0.0.1:0").await.unwrap();let addr=l.local_addr().unwrap();
        let send=async{let(mut s,_)=l.accept().await.unwrap();s.write_all(&header).await.unwrap();};
        let recv=async{let s=TcpStream::connect(addr).await.unwrap();let mut socket=RpPairingSocket::new(s);assert!(socket.recv_plain().await.is_err());};
        tokio::join!(send,recv);
    }
}

#[tokio::test]
async fn srp_authenticated_but_unsigned_or_mismatched_m5_never_commits_peer_pin(){
    use tokio::net::{TcpListener,TcpStream};
    for fault in 0..4 {
        let l=TcpListener::bind("127.0.0.1:0").await.unwrap();let addr=l.local_addr().unwrap();
        let server=async{
            let (s,_)=l.accept().await.unwrap();let mut r=RpPairingFile::generate("accessory");let before=r.to_bytes();
            let mut h=PairableHost::new(RpPairingSocket::new_device(s),PairableHostInfo::generate("accessory","fixture")).with_setup_pin("123456".into()).unwrap();
            assert!(h.accept(&mut r, |_|async{}).await.is_err());assert_eq!(r.to_bytes(),before);assert!(r.peer_public_key.is_none());
        };
        let controller=async{
            let s=TcpStream::connect(addr).await.unwrap();let mut socket=RpPairingSocket::new(s);
            socket.send_plain(plist!({"request":{"_0":{"handshake":{"_0":{"hostOptions":{"attemptPairVerify":false},"wireProtocolVersion":26}}}}}),0).await.unwrap();socket.recv_plain().await.unwrap();
            let mut c=RemotePairingClient::new(socket,"controller");let rec=RpPairingFile::generate("controller");
            let(salt,pubkey,pin)=c.request_pair_consent(||async{"123456".into()}).await.unwrap();
            let secret=c.init_srp_context(&salt,&pubkey,&pin).await.unwrap();
            let mut x=[0;32];Hkdf::<Sha512>::new(Some(b"Pair-Setup-Controller-Sign-Salt"),&secret).expand(b"Pair-Setup-Controller-Sign-Info",&mut x).unwrap();
            if fault==2{x[0]^=1;}
            let msg=[x.as_slice(),rec.identifier.as_bytes(),rec.e_public_key.as_bytes().as_slice()].concat();
            let mut es=identity(&rec.e_private_key,&rec.identifier,msg);
            if fault==0{es.pop();}else if fault==1{es[2].data[0]^=1;}
            let info=plist!({"accountID":if fault==3{"mismatch"}else{rec.identifier.as_str()},"altIRK":plist::Value::Data(vec![3;16]),"model":"fixture","name":"fixture","remotepairing_udid":"fixture"});
            es.push(entry(T::Info,opack::plist_to_opack(&info)));
            let mut k=[0;32];Hkdf::<Sha512>::new(Some(b"Pair-Setup-Encrypt-Salt"),&secret).expand(b"Pair-Setup-Encrypt-Info",&mut k).unwrap();
            let cipher=ChaCha20Poly1305::new(Key::from_slice(&k));let enc=cipher.encrypt(Nonce::from_slice(b"\0\0\0\0PS-Msg05"),tlv::serialize_tlv8(&es).as_slice()).unwrap();
            let data=tlv::serialize_tlv8(&[entry(T::State,vec![5]),entry(T::EncryptedData,enc)]);
            c.send_pairing_data(plist!({"data":RpPairingSocket::<TcpStream>::serialize_bytes(&data),"kind":"setupManualPairing","startNewSession":false})).await.unwrap();
        };
        tokio::join!(server,controller);
    }
}
