use super::*;
use std::{cell::RefCell,rc::Rc};
fn field(out:&mut Vec<u8>, v:&[u8]) { out.extend((v.len() as u32).to_be_bytes());out.extend(v); }
fn encode(parts:&[&[u8]])->Vec<u8> { let mut b=vec![];for p in parts { field(&mut b,p) } b }
fn request()->(Request,Vec<u8>) {
    let raw=encode(&[b"MirsaNativeRefresh/v4/request",&4u64.to_be_bytes(),&[1;32],
        &1u64.to_be_bytes(),&[2;32],&[3;32],&1800000000u64.to_be_bytes(),&1800000600u64.to_be_bytes(),&[4;32],&[5;32]]);
    (Request::parse(&raw).unwrap(),raw)
}
fn envelope(raw:&[u8],device:&[u8])->Vec<u8> {
    let aad=encode(&[b"MirsaNativeRefresh/v4/aad",raw,&[6;32],device,&[5;32],&[4;32]]);
    encode(&[b"MirsaNativeRefresh/v4/envelope",&aad,&[7;12],b"ciphertext",&[8;16]])
}
fn fixture()->serde_json::Value {
    serde_json::from_str(include_str!("../../../scripts/tests/native-handoff-v4/v4-inputs.json")).unwrap()
}
fn fixture_bytes(key:&str)->Vec<u8> {
    use base64::Engine;
    base64::engine::general_purpose::STANDARD.decode(fixture()[key].as_str().unwrap()).unwrap()
}
fn plaintext(r:&Request,device:&[u8])->Vec<u8> {
    let pair=fixture_bytes("pairing_xml_base64");let cert=fixture_bytes("certificate_der_base64");
    let key=fixture_bytes("private_key_pkcs8_der_base64");
    encode(&[b"MirsaNativeRefresh/v4/payload",&r.id,&r.generation.to_be_bytes(),&r.challenge,
        device,&r.authority,&r.target,&pair,&cert,&key,b"test@example.invalid"])
}
type Shared=Rc<RefCell<State>>;
struct Store { state:Shared, writes:usize, fail_on:usize }
impl AtomicStore for Store {
    fn load(&mut self)->Result<State>{Ok(self.state.borrow().clone())}
    fn replace(&mut self,rev:u64,new:State)->Result<()>{
        self.writes+=1;
        if self.writes==self.fail_on { return Err(Error::Persistence) }
        if self.state.borrow().revision!=rev {return Err(Error::Generation)}
        *self.state.borrow_mut()=new;Ok(())
    }
}
struct Time {utc:u64,mono:Rc<RefCell<u64>>,boot:[u8;32]}
impl Clock for Time {
    fn utc(&mut self)->u64{self.utc}
    fn monotonic(&mut self)->u64{*self.mono.borrow()}
    fn boot(&mut self)->[u8;32]{self.boot}
}
struct Channel {
    binding:SessionBinding, reply:u8, fs:bool, reads:usize, calls:usize,
    data:Vec<u8>, mutate_binding:bool, unchanged:bool, rotation:Option<Shared>,
}
impl PrivateChannel for Channel {
    fn binding(&mut self)->Result<SessionBinding> {
        self.calls+=1;
        let mut b=self.binding.clone();
        if self.mutate_binding && self.calls>1 {b.instance=[99;32]}
        Ok(b)
    }
    fn vend_container_reply(&mut self)->Result<HouseReply<'static>> {
        Ok(match self.reply {0=>HouseReply::CompleteOnly,1=>HouseReply::Error("denied"),_=>HouseReply::Malformed})
    }
    fn private_fs_authority(&mut self)->Result<()>{
        if !self.fs {return Err(Error::NotConfigured)} Ok(())
    }
    fn read_bounded(&mut self,limit:usize)->Result<Vec<u8>>{
        self.reads+=1;
        if let Some(s)=&self.rotation {s.borrow_mut().revision+=1}
        if self.data.len()>limit {return Err(Error::Bound)}
        Ok(self.data.clone())
    }
    fn recheck_unchanged(&mut self,_:&Request)->Result<()> {
        if !self.unchanged {return Err(Error::Generation)} Ok(())
    }
}
struct Authority {plain:Vec<u8>,valid:bool,peers:usize,fail_peer:bool,
    expiry:Option<Rc<RefCell<u64>>>}
impl CredentialAuthority for Authority {
    fn decrypt(&mut self,_:&Pending,_:&Envelope<'_>)->Result<Zeroizing<Vec<u8>>>{Ok(Zeroizing::new(self.plain.clone()))}
    fn validate_credentials(&mut self,_:&Payload<'_>,_:&typed_credentials::InspectedCredentials,_:&Aad<'_>)->Result<[u8;32]>{
        if !self.valid {return Err(Error::Payload)} Ok([22;32])
    }
    fn verify_peer_once(&mut self,_:[u8;32],_:&Request)->Result<()>{
        self.peers+=1;
        if let Some(t)=&self.expiry {*t.borrow_mut()=601;}
        if self.fail_peer {return Err(Error::Channel)} Ok(())
    }
}
fn setup()->(Store,Channel,Authority,Time) {
    let(r,raw)=request();
    let s=State {revision:1,pending:Some(Pending {request:r.clone(),raw:raw.clone(),
        monotonic_deadline:600,boot:[9;32],verifying:false}),consumed:vec![],active:Some([11;32])};
    (Store{state:Rc::new(RefCell::new(s)),writes:0,fail_on:0},
     Channel{binding:SessionBinding {instance:[10;32],live:"TEST-DEVICE-04".into(),
        saved:"TEST-DEVICE-04".into(),authority:[4;32],signed_target:[5;32]},
        reply:0,fs:true,reads:0,calls:0,data:envelope(&raw,b"TEST-DEVICE-04"),
        mutate_binding:false,unchanged:true,rotation:None},
     Authority{plain:plaintext(&r,b"TEST-DEVICE-04"),valid:true,peers:0,
        fail_peer:false,expiry:None},
     Time{utc:1800000001,mono:Rc::new(RefCell::new(1)),boot:[9;32]})
}
#[test] fn synthetic_success_commits_consumed_and_active_together(){
    let(mut s,mut c,mut a,mut t)=setup();
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Ok(()));
    assert_eq!(a.peers,1);let out=s.state.borrow();
    assert!(out.pending.is_none());assert_eq!(out.active,Some([22;32]));
    assert_eq!(out.consumed,vec![[1;32]]);
}
#[test] fn replay_is_zero_access(){
    let(mut s,mut c,mut a,mut t)=setup();
    s.state.borrow_mut().consumed.push([1;32]);
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Replay));assert_eq!(c.calls,0);
}
#[test] fn absent_or_mismatched_live_id_is_zero_access_and_write(){
    for live in ["","FOREIGN-DEVICE","TEST_DEVICE","x\n"] {
        let(mut s,mut c,mut a,mut t)=setup();c.binding.live=live.into();
        assert!(receive(&mut s,&mut c,&mut a,&mut t).is_err());
        assert_eq!(c.reads,0);assert_eq!(s.writes,0);assert_eq!(a.peers,0);
    }
}
#[test] fn wrong_target_or_authority_is_zero_access(){
    for target in [true,false] {
        let(mut s,mut c,mut a,mut t)=setup();
        if target {c.binding.signed_target=[99;32]}else{c.binding.authority=[99;32]}
        assert!(receive(&mut s,&mut c,&mut a,&mut t).is_err());assert_eq!(c.reads,0);assert_eq!(s.writes,0);
    }
}
#[test] fn failed_or_malformed_vend_has_no_afc_reads(){
    for reply in [1,2,3] {let(mut s,mut c,mut a,mut t)=setup();c.reply=reply;
        assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Channel));
        assert_eq!(c.reads,0);assert_eq!(s.writes,0);}
}
#[test] fn unsupported_fs_has_no_fallback(){
    let(mut s,mut c,mut a,mut t)=setup();c.fs=false;
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::NotConfigured));assert_eq!(c.reads,0);
}
#[test] fn malformed_wire_preserves_active(){
    for i in 0..20 {
        let(mut s,mut c,mut a,mut t)=setup();c.data.truncate(i);
        assert!(receive(&mut s,&mut c,&mut a,&mut t).is_err());
        assert_eq!(s.state.borrow().active,Some([11;32]));assert_eq!(a.peers,0);
    }
}
#[test] fn foreign_payload_and_request_substitutions(){
    for payload in [true,false] {
        let(mut s,mut c,mut a,mut t)=setup();let(mut r,_)=request();
        if payload {a.plain=plaintext(&r,b"FOREIGN-DEVICE")} else {
            r.generation=2;
            // change exact request generation while retaining syntactically valid encoding
            let raw=encode(&[b"MirsaNativeRefresh/v4/request",&4u64.to_be_bytes(),&r.id,
                &r.generation.to_be_bytes(),&r.challenge,&r.recipient,&r.created.to_be_bytes(),
                &r.expires.to_be_bytes(),&r.authority,&r.target]);
            c.data=envelope(&raw,b"TEST-DEVICE-04");
        }
        assert!(receive(&mut s,&mut c,&mut a,&mut t).is_err());assert_eq!(a.peers,0);
    }
}
#[test] fn expiry_and_restart_are_failclosed(){
    for mode in 0..3 {
        let(mut s,mut c,mut a,mut t)=setup();
        match mode {0=>t.utc=1800000600,1=>*t.mono.borrow_mut()=600,_=>t.boot=[8;32]}
        assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Expired));assert_eq!(c.calls,0);
    }
}
#[test] fn expiration_after_peer_cannot_commit(){
    let(mut s,mut c,mut a,mut t)=setup();a.expiry=Some(t.mono.clone());
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Expired));
    assert_eq!(s.state.borrow().active,Some([11;32]));assert!(s.state.borrow().pending.as_ref().unwrap().verifying);
}
#[test] fn concurrent_rotation_is_rechecked_after_read(){
    let(mut s,mut c,mut a,mut t)=setup();c.rotation=Some(s.state.clone());
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Generation));assert_eq!(a.peers,0);
}
#[test] fn changed_session_or_request_prevents_commit(){
    for session in [true,false] {
        let(mut s,mut c,mut a,mut t)=setup();
        if session {c.mutate_binding=true}else{c.unchanged=false}
        assert!(receive(&mut s,&mut c,&mut a,&mut t).is_err());
        assert_eq!(s.state.borrow().active,Some([11;32]));
    }
}
#[test] fn failure_to_persist_reservation_never_calls_peer(){
    let(mut s,mut c,mut a,mut t)=setup();s.fail_on=1;
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Persistence));
    assert_eq!(a.peers,0);assert_eq!(s.state.borrow().active,Some([11;32]));
}
#[test] fn commit_failure_does_not_expose_or_replace_credentials(){
    let(mut s,mut c,mut a,mut t)=setup();s.fail_on=2;
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Persistence));
    assert_eq!(s.state.borrow().active,Some([11;32]));assert!(s.state.borrow().consumed.is_empty());
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Replay));assert_eq!(a.peers,1);
}
#[test] fn peer_error_is_one_shot_even_on_new_receive(){
    let(mut s,mut c,mut a,mut t)=setup();a.fail_peer=true;
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Channel));
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Replay));assert_eq!(a.peers,1);
}
#[test] fn exhausted_history_does_not_forget_replays(){
    let(mut s,mut c,mut a,mut t)=setup();s.state.borrow_mut().consumed=vec![[99;32];MAX_HISTORY];
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Bound));assert_eq!(c.calls,0);
}
#[test] fn invalid_credential_authority_cannot_commit(){
    let(mut s,mut c,mut a,mut t)=setup();a.valid=false;
    assert_eq!(receive(&mut s,&mut c,&mut a,&mut t),Err(Error::Payload));assert_eq!(s.writes,0);
}
#[test] fn trailing_fields_and_oversized_lengths_rejected(){
    let(_,mut raw)=request();raw.push(0);assert!(Request::parse(&raw).is_err());
    let mut f=Frames::new(&[255,255,255,255],10).unwrap();
    assert_eq!(f.field(4096),Err(Error::Bound));
}
#[test] fn original_raw_xml_real_fixture_and_mutations(){
    let raw=fixture_bytes("pairing_xml_base64");
    let text=std::str::from_utf8(&raw).unwrap();
    let valid=raw_pairing::validate(&raw,"TEST-DEVICE-04").unwrap();
    assert!(valid.peer_alt_irk.is_none());
    assert!(raw_pairing::validate(&raw,"FOREIGN-DEVICE").is_err());
    let mutations=[
        format!("{text}garbage"),format!("{text}{text}"),
        text.replace("</dict>","<key>unknown</key><string>x</string></dict>"),
        text.replace("</dict>","<key>peer_alt_irk</key><data></data></dict>"),
        text.replace("</dict>","<key>identifier</key><string>duplicate</string></dict>"),
        text.replace("</dict>","</dict><dict></dict>"),
        text.replace("<key>private_key</key>","<key>private_key</key><!--comment-->"),
        text.replace("<key>private_key</key>","<key>private_key</key><?unsafe x?>"),
        text.replace("<key>identifier</key>","<key>identifier</key><integer>1</integer><key>identifier</key>"),
        text.replace("<key>peer_udid</key>","<key>peer_udid</key><dict></dict>"),
        text.replace("</dict>","<key>peer_name</key><string>\u{0}</string></dict>"),
    ];
    for (i,m) in mutations.iter().enumerate(){assert!(raw_pairing::validate(m.as_bytes(),"TEST-DEVICE-04").is_err(),"{i}")}
    assert!(raw_pairing::validate(&vec![b' ';65537],"TEST-DEVICE-04").is_err());
}
fn unhex(s:&str)->Vec<u8>{
    s.as_bytes().chunks_exact(2).map(|a|u8::from_str_radix(std::str::from_utf8(a).unwrap(),16).unwrap()).collect()
}
fn python_vector()->serde_json::Value{
    serde_json::from_str(include_str!("../../../scripts/tests/native-handoff-v4/python-frozen.json")).unwrap()
}
#[test] fn real_rust_aead_opens_independent_frozen_python_typed_envelope(){
    let p=python_vector();let bytes=unhex(p["envelope_hex"].as_str().unwrap());
    let env=Envelope::parse(&bytes).unwrap();
    let key:[u8;32]=unhex(fixture()["recipient_x25519_private_hex"].as_str().unwrap()).try_into().unwrap();
    let key=x25519_dalek::StaticSecret::from(key);
    let plain=crypto::open(&key,&env).unwrap();
    assert_eq!(plain.as_slice(),unhex(p["plaintext_hex"].as_str().unwrap()));
    let payload=Payload::parse(&plain,&env.aad).unwrap();
    let inspected=typed_credentials::inspect(&payload,env.aad.device,1800000001).unwrap();
    assert_eq!(inspected.pairing.peer_udid,"TEST-DEVICE-04");
    for i in [bytes.len()-1,bytes.len()/2,bytes.len()-22]{
        let mut changed=bytes.clone();changed[i]^=1;
        if let Ok(e)=Envelope::parse(&changed){assert!(crypto::open(&key,&e).is_err())}
    }
    let wrong=x25519_dalek::StaticSecret::from([55;32]);
    assert!(crypto::open(&wrong,&env).is_err());
}
#[test] fn strict_raw_ed25519_points_and_host_key_ownership(){
    use base64::{Engine,engine::general_purpose::STANDARD};
    let bytes=fixture_bytes("pairing_xml_base64");let text=String::from_utf8(bytes).unwrap();
    let host=unhex(fixture()["host_public_hex"].as_str().unwrap());
    // Replace the original public key with a canonical, valid but WRONG peer key.
    let wrong=STANDARD.encode(unhex(fixture()["peer_public_hex"].as_str().unwrap()));
    let mismatch=text.replacen(&STANDARD.encode(&host),&wrong,1);
    assert_ne!(mismatch,text);assert!(raw_pairing::validate(mismatch.as_bytes(),"TEST-DEVICE-04").is_err());
    for point in [[0u8;32],[255u8;32],{let mut x=[0u8;32];x[0]=1;x}]{
        let invalid=text.replacen(&STANDARD.encode(&host),&STANDARD.encode(point),1);
        assert!(raw_pairing::validate(invalid.as_bytes(),"TEST-DEVICE-04").is_err());
    }
}
#[test] fn complete_bounded_reads_require_real_eof(){
    assert_eq!(crypto::bounded_complete_chunks([Ok(vec![1,2]),Ok(vec![3])],3,true).unwrap(),vec![1,2,3]);
    assert!(crypto::bounded_complete_chunks([Ok(vec![1,2]),Ok(vec![3])],3,false).is_err());
    assert!(crypto::bounded_complete_chunks([Ok(vec![1,2,3,4])],3,true).is_err());
    assert!(crypto::bounded_complete_chunks([Err(Error::Channel)],3,true).is_err());
}
#[test] fn corrupt_raw_pairing_never_reaches_authority_or_reserves(){
    let(mut s,mut c,mut a,mut t)=setup();
    let raw=fixture_bytes("pairing_xml_base64");
    let start=a.plain.windows(raw.len()).position(|w|w==raw).unwrap();
    a.plain[start]^=1;
    assert!(receive(&mut s,&mut c,&mut a,&mut t).is_err());
    assert_eq!(s.writes,0);assert_eq!(a.peers,0);assert_eq!(s.state.borrow().active,Some([11;32]));
}
#[test] fn zero_and_noncanonical_x25519_rejected(){
    assert!(crypto::canonical_x25519(&[255;32]).is_err());
    let p=python_vector();let bytes=unhex(p["envelope_hex"].as_str().unwrap());
    let mut env=Envelope::parse(&bytes).unwrap();
    let key:[u8;32]=unhex(fixture()["recipient_x25519_private_hex"].as_str().unwrap()).try_into().unwrap();
    let key=x25519_dalek::StaticSecret::from(key);
    env.aad.sender=[0;32];assert!(crypto::open(&key,&env).is_err());
}
#[test] fn actual_house_arrest_xml_gate_rejects_ambiguity_before_afc(){
    use house_arrest_gate::{Wire,vend_before_afc};
    let success=b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>Status</key><string>Complete</string></dict></plist>";
    struct W{binding:SessionBinding,body:Vec<u8>,sent:usize,reads:usize,afc:usize,extra:u32,rotate:bool}
    impl Wire for W{
        fn current_binding(&mut self)->Result<SessionBinding>{let mut b=self.binding.clone();if self.rotate&&self.reads>0{b.instance=[0;32]}Ok(b)}
        fn send_exact_vend_container(&mut self)->Result<()>{self.sent+=1;Ok(())}
        fn read_exact(&mut self,n:usize)->Result<Vec<u8>>{self.reads+=1;if self.reads==1{assert_eq!(n,4);Ok(((self.body.len() as u32)+self.extra).to_be_bytes().to_vec())}else{Ok(self.body.clone())}}
        fn construct_afc(&mut self)->Result<()>{self.afc+=1;Ok(())}
    }
    let(_,c,_,_)=setup();
    let make=|body:Vec<u8>|W{binding:c.binding.clone(),body,sent:0,reads:0,afc:0,extra:0,rotate:false};
    let mut w=make(success.to_vec());assert_eq!(vend_before_afc(&mut w,&c.binding),Ok(()));assert_eq!(w.afc,1);
    let text=std::str::from_utf8(success).unwrap();
    for raw in [text.replace("Complete","Denied"),text.replace("Status","Error"),
        text.replace("</dict>","<key>Status</key><string>Complete</string></dict>"),
        text.replace("</dict>","<key>Error</key><string>Denied</string></dict>"),
        text.replace("</dict>","<key>Unknown</key><true/></dict>"),format!("{text}garbage"),
        format!("{text}{text}"),text.replace("<string>","<string a=\"x\">"),
        text.replace("Complete","Com<![CDATA[plete]]>"),text.replace("<dict>","<dict><!--comment-->"),
        "bplist00\0\0\0".into()]{
        let mut w=make(raw.into_bytes());assert!(vend_before_afc(&mut w,&c.binding).is_err());assert_eq!(w.afc,0);
    }
    let mut w=make(success.to_vec());w.binding.live.clear();assert!(vend_before_afc(&mut w,&c.binding).is_err());assert_eq!((w.sent,w.reads,w.afc),(0,0,0));
    let mut w=make(success.to_vec());w.extra=5000;assert!(vend_before_afc(&mut w,&c.binding).is_err());assert_eq!((w.reads,w.afc),(1,0));
    let mut w=make(success.to_vec());w.extra=1;assert!(vend_before_afc(&mut w,&c.binding).is_err());assert_eq!(w.afc,0);
    let mut w=make(success.to_vec());w.rotate=true;assert!(vend_before_afc(&mut w,&c.binding).is_err());assert_eq!(w.afc,0);
}
#[test] fn session_rotated_during_vend_is_zero_private_reads_or_writes(){
    let(mut s,mut c,mut a,mut t)=setup();c.mutate_binding=true;
    assert!(receive(&mut s,&mut c,&mut a,&mut t).is_err());
    assert_eq!((c.reads,s.writes,a.peers),(0,0,0));
}

#[test] fn exact_rsa2048_accepts_original_matching_pair(){
    use rsa::traits::PublicKeyParts;
    let pairing=fixture_bytes("pairing_xml_base64");
    let certificate=fixture_bytes("certificate_der_base64");
    let key=fixture_bytes("private_key_pkcs8_der_base64");
    let payload=Payload{pairing:&pairing,certificate:&certificate,key:&key,account:"public-test@example.invalid"};
    let inspected=typed_credentials::inspect(&payload,"TEST-DEVICE-04",1800000001).unwrap();
    assert_eq!(inspected.private_key.n().bits(),2048);
}
#[test] fn exact_rsa2048_rejects_valid_matching_3072_and_4096_pairs(){
    use base64::{Engine,engine::general_purpose::STANDARD};
    use rsa::{RsaPrivateKey,RsaPublicKey,traits::PublicKeyParts,pkcs8::DecodePrivateKey,pkcs1::DecodeRsaPublicKey};
    use x509_cert::{Certificate,der::Decode};
    let fixture:serde_json::Value=serde_json::from_str(include_str!(
        "../../../scripts/tests/native-handoff-v4/rsa-width-public-synthetic.json")).unwrap();
    let pairing=fixture_bytes("pairing_xml_base64");
    for case in fixture["cases"].as_array().unwrap(){
        let bits=case["bits"].as_u64().unwrap() as usize;
        let certificate=STANDARD.decode(case["certificate_der_base64"].as_str().unwrap()).unwrap();
        let key=STANDARD.decode(case["private_key_pkcs8_der_base64"].as_str().unwrap()).unwrap();
        let rsa=RsaPrivateKey::from_pkcs8_der(&key).unwrap();
        rsa.validate().unwrap();
        assert_eq!(rsa.n().bits(),bits);
        let cert=Certificate::from_der(&certificate).unwrap();
        let spki=&cert.tbs_certificate.subject_public_key_info;
        let public=RsaPublicKey::from_pkcs1_der(spki.subject_public_key.as_bytes().unwrap()).unwrap();
        assert_eq!(public,RsaPublicKey::from(&rsa));
        let validity=&cert.tbs_certificate.validity;
        let now=validity.not_before.to_unix_duration().as_secs()+1;
        assert!(now<validity.not_after.to_unix_duration().as_secs());
        let payload=Payload{pairing:&pairing,certificate:&certificate,key:&key,account:"public-test@example.invalid"};
        assert!(matches!(typed_credentials::inspect(&payload,"TEST-DEVICE-04",now),Err(Error::Payload)));
    }
}
