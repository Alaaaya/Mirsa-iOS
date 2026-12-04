use super::*;
use ed25519_dalek::{Signer,SigningKey};
#[derive(Default)]
pub(super) struct Memory { pub(super) data:BTreeMap<String,Vec<u8>>, pub(super) calls:usize, pub(super) fault:Option<(usize,bool)>, pub(super) deletes:Vec<String> }
impl Memory {
    fn before(&mut self)->Result<()> {self.calls+=1;if self.fault==Some((self.calls,false)){return Err(Error::Storage);} Ok(())}
    fn after(&self)->Result<()> {if self.fault==Some((self.calls,true)){return Err(Error::Storage);}Ok(())}
}
impl ImmutableStorage for Memory {
    fn read(&mut self,k:&str)->Result<Option<Vec<u8>>>{self.before()?;let v=self.data.get(k).cloned();self.after()?;Ok(v)}
    fn add(&mut self,k:&str,v:&[u8])->Result<()>{self.before()?;if self.data.contains_key(k){return Err(Error::Conflict);}self.data.insert(k.into(),v.into());self.after()}
    fn delete(&mut self,k:&str)->Result<()>{self.before()?;self.data.remove(k);self.deletes.push(k.into());self.after()}
    fn keys(&mut self)->Result<Vec<String>>{self.before()?;let v=self.data.keys().cloned().collect();self.after()?;Ok(v)}
}
pub(super) struct Source {fence:Option<Fence>,root:VerifyingKey,floor:u64}
impl FenceSource for Source {
    fn current(&mut self)->Result<Fence>{self.fence.take().ok_or(Error::Untrusted)}
    fn root(&self)->VerifyingKey{self.root}
    fn minimum_epoch(&self)->u64{self.floor}
}
fn sign(k:&SigningKey,bytes:Vec<u8>)->Signed{Signed{signature:k.sign(&bytes).to_bytes(),bytes}}
fn context()->Context{Context{relationship:[1;32],identity:[2;32],policy:[3;32]}}
pub(super) fn fixture()->(Snapshot,Fence,SigningKey,Memory){
    let key=SigningKey::from_bytes(&[41;32]);
    let mut s=Snapshot{commits:BTreeMap::new(),anchors:BTreeMap::new(),credentials:BTreeMap::new()};
    let mut store=Memory::default();
    for g in 1..=3 {
        let cred=Credential{bytes:vec![g as u8;10],fingerprint:[g as u8;32],session:[(g+10) as u8;32]};
        let pred=if g>1{hash(&s.commits[&(g-1)].0.canonical())}else{[0;32]};
        let c=Commit{generation:g,prior:g-1,session:cred.session,credential:hash(&cred.canonical().unwrap()),
            verified:cred.verified(&context()).unwrap(),predecessor:pred,context:context()};
        let a=Anchor{generation:g,predecessor_generation:g-1,commit:hash(&c.canonical()),predecessor_commit:pred,
            predecessor_anchor:if g>1{hash(&s.anchors[&(g-1)].0.canonical())}else{[0;32]},session:cred.session,context:context()};
        let cp=sign(&key,c.canonical());let ap=sign(&key,a.canonical());
        store.data.insert(format!("commit.{g}"),stored_signed(&c.canonical(),&cp));
        store.data.insert(format!("credential.{g}"),cred.canonical().unwrap());
        store.data.insert(format!("verified.{g}"),c.verified.to_vec());
        store.data.insert(format!("anchor.{g}"),stored_signed(&a.canonical(),&ap));
        s.commits.insert(g,(c,cp));s.anchors.insert(g,(a,ap));s.credentials.insert(g,cred);
    }
    let mut f=Fence{epoch:7,generation:3,commit:hash(&s.commits[&3].0.canonical()),anchor:hash(&s.anchors[&3].0.canonical()),
        revoke_through:0,revoked_fingerprints:vec![],established_generation:2,established_commit:hash(&s.commits[&2].0.canonical()),established_anchor:hash(&s.anchors[&2].0.canonical()),context:context(),signed:sign(&key,vec![])};
    f.signed=sign(&key,f.canonical().unwrap());
    (s,f,key,store)
}
fn tx<'a>(m:&'a mut Memory,f:&'a mut Source)->Transaction<'a,Memory,Source>{
    Transaction{storage:m,source:f,_guard:HeldOwner::Owned(ownership::Guard{file:None}),poisoned:false}
}
pub(super) fn source(f:Fence,k:&SigningKey)->Source{Source{fence:Some(f),root:k.verifying_key(),floor:7}}
#[test] fn retained_checkpoint_accepts_rotation_and_genesis_gap(){
    let (mut s,f,k,_)=fixture();
    s.commits.remove(&1);s.anchors.remove(&1);s.credentials.remove(&1);
    let a=authorize(&s,&f,&k.verifying_key(),7).unwrap();
    assert_eq!(a.generation,3);assert_eq!(cleanup_authorized(&s,&f,&k.verifying_key(),&a),Ok(()));
    assert_ne!(s.commits[&3].0.session,s.commits[&2].0.session);
}
#[test] fn invalid_signature_wrong_root_and_context_rejected(){
    let (s,mut f,k,_)=fixture();
    f.signed.signature[3]^=1;assert!(authorize(&s,&f,&k.verifying_key(),7).is_err());
    let (s,f,_,_)=fixture();let wrong=SigningKey::from_bytes(&[66;32]);
    assert!(authorize(&s,&f,&wrong.verifying_key(),7).is_err());
    let (s,mut f,k,_)=fixture();f.context.identity=[9;32];
    assert!(authorize(&s,&f,&k.verifying_key(),7).is_err());
}
#[test] fn rollback_conflict_and_revocation(){
    let (mut s,mut f,k,_)=fixture();
    assert!(matches!(authorize(&s,&f,&k.verifying_key(),8),Err(Error::Rollback)));
    s.anchors.insert(99,s.anchors[&3].clone());
    assert!(matches!(authorize(&s,&f,&k.verifying_key(),7),Err(Error::Conflict)));
    s.anchors.remove(&99);f.revoke_through=3;f.signed=sign(&k,f.canonical().unwrap());
    assert!(matches!(authorize(&s,&f,&k.verifying_key(),7),Err(Error::Revoked)));
    f.revoke_through=0;f.revoked_fingerprints=vec![[3;32]];f.signed=sign(&k,f.canonical().unwrap());
    assert!(matches!(authorize(&s,&f,&k.verifying_key(),7),Err(Error::Revoked)));
}
#[test] fn anchor_failure_never_rolls_back_valid_commit(){
    let (mut s,f,k,mut m)=fixture();
    s.anchors.remove(&3);m.data.remove("anchor.3");
    let mut f=source(f,&k);assert_eq!(tx(&mut m,&mut f).selected_generation(&s),Ok(3));
    let (_,f,k,_)=fixture();let mut f=source(f,&k);
    assert!(tx(&mut m,&mut f).cleanup(&s).is_err());assert!(m.deletes.is_empty());
}
#[test] fn cleanup_retains_prior_revokes_and_reservations(){
    let (s,f,k,mut m)=fixture();
    m.data.insert("revoke.1".into(),vec![8]);m.data.insert("reserve.7".into(),vec![1;32]);m.data.insert("complete.7".into(),vec![1;32]);
    let mut f=source(f,&k);tx(&mut m,&mut f).cleanup(&s).unwrap();
    assert_eq!(m.deletes,vec!["commit.1","verified.1","credential.1","anchor.1"]);
    for key in ["commit.2","credential.2","anchor.2","commit.3","revoke.1","reserve.7"] {assert!(m.data.contains_key(key));}
}
#[test] fn forged_truncated_anchor_and_partial_readback_prevent_cleanup(){
    for mutation in 0..4 {
        let (mut s,f,k,mut m)=fixture();
        match mutation {
            0=>{s.anchors.get_mut(&3).unwrap().0.predecessor_anchor=[99;32];},
            1=>{s.anchors.get_mut(&3).unwrap().1.signature[2]^=1;},
            2=>{m.data.insert("anchor.3".into(),vec![1,2]);},
            _=>{s.anchors.get_mut(&2).unwrap().0.commit=[77;32];}
        }
        let mut f=source(f,&k);assert!(tx(&mut m,&mut f).cleanup(&s).is_err());assert!(m.deletes.is_empty());
    }
}
#[test] fn every_cleanup_call_crash_preserves_prior_current_and_revokes(){
    let (s,f,k,mut baseline)=fixture();let mut src=source(f,&k);tx(&mut baseline,&mut src).cleanup(&s).unwrap();
    let calls=baseline.calls;
    for n in 1..=calls {for after in [false,true]{
        let (s,f,k,mut m)=fixture();m.data.insert("revoke.1".into(),vec![7]);m.fault=Some((n,after));
        let mut src=source(f,&k);let _=tx(&mut m,&mut src).cleanup(&s);
        for key in ["commit.2","credential.2","anchor.2","commit.3","credential.3","anchor.3","revoke.1"]{assert!(m.data.contains_key(key));}
    }}
}
#[test] fn unresolved_writer_does_not_suppress_durable_committed_new(){
    let (s,f,k,mut m)=fixture();m.data.insert("reserve.99".into(),vec![4;32]);
    let mut src=source(f,&k);assert_eq!(tx(&mut m,&mut src).selected_generation(&s),Ok(3));
    let (_,f,k,_)=fixture();let mut src=source(f,&k);
    assert_eq!(tx(&mut m,&mut src).discard_pending(4),Err(Error::UnresolvedWriter));
}
#[test] fn forged_completion_noncanonical_id_and_duplicate_reservation_stop(){
    for key in ["reserve.01","reserve.0","reserve.x","reserve.1"] {
        let (_,f,k,mut m)=fixture();m.data.insert(key.into(),vec![1;32]);m.data.insert("complete.1".into(),vec![2;32]);
        let mut src=source(f,&k);assert!(tx(&mut m,&mut src).discard_pending(4).is_err());
    }
    let (_,f,k,mut m)=fixture();let mut src=source(f,&k);
    let mut t=tx(&mut m,&mut src);
    t.reserve_and_add(7,RecordKey::new(Kind::Verified,4),&[1]).unwrap();
    assert!(t.reserve_and_add(7,RecordKey::new(Kind::Credential,4),&[2]).is_err());
}
#[test] fn each_reservation_call_fault_blocks_reuse_and_pending_gc(){
    let (_,f,k,mut m)=fixture();let mut src=source(f,&k);
    tx(&mut m,&mut src).reserve_and_add(1,RecordKey::new(Kind::Credential,4),&[4]).unwrap();let calls=m.calls;
    for n in 1..=calls {for after in [false,true]{
        let (_,f,k,mut m)=fixture();m.fault=Some((n,after));let mut src=source(f,&k);
        let _=tx(&mut m,&mut src).reserve_and_add(1,RecordKey::new(Kind::Credential,4),&[4]);
        m.fault=None;
        if m.data.contains_key("reserve.1") && !m.data.contains_key("complete.1"){
            let (_,f,k,_)=fixture();let mut src=source(f,&k);
            assert_eq!(tx(&mut m,&mut src).discard_pending(4),Err(Error::UnresolvedWriter));
        }
    }}
}
#[test] fn exact_durable_commit_credential_verified_readback_required(){
    for key in ["commit.3","credential.3","verified.3"]{
        let (s,f,k,mut m)=fixture();m.data.insert(key.into(),vec![0]);let mut src=source(f,&k);
        assert_eq!(tx(&mut m,&mut src).selected_generation(&s),Ok(2));
    }
}
#[test] fn no_arbitrary_use_callback_or_autocommit(){
    let (_,f,k,mut m)=fixture();let mut src=source(f,&k);
    assert_eq!(tx(&mut m,&mut src).use_selected(),Err(Error::Unsupported));
    let before=m.data.clone();let (_,f,k,_)=fixture();let mut src=source(f,&k);
    tx(&mut m,&mut src).discard_pending(5).unwrap();
    for (key,value) in before {assert_eq!(m.data.get(&key),Some(&value));}
    assert_eq!(RecordKey::parse("commit.01"),Err(Error::Invalid));
}

#[test] fn retained_prior_anchor_must_be_persisted_and_consistent(){
    for bad in 0..4 {
        let (mut s,f,k,mut m)=fixture();
        match bad {
            0=>{m.data.remove("anchor.2");},
            1=>{m.data.insert("anchor.2".into(),vec![1]);},
            2=>{s.credentials.get_mut(&2).unwrap().bytes=vec![88];m.data.insert("credential.2".into(),s.credentials[&2].canonical().unwrap());},
            _=>{let (a,p)=s.anchors.get_mut(&2).unwrap();a.session=[99;32];*p=sign(&k,a.canonical());}
        }
        let mut src=source(f,&k);assert!(tx(&mut m,&mut src).cleanup(&s).is_err());assert!(m.deletes.is_empty());
    }
}
#[test] fn deletion_death_leaves_journal_fence_and_blocks_restart_mutation(){
    let (_,f,k,mut baseline)=fixture();let mut src=source(f,&k);
    tx(&mut baseline,&mut src).discard_pending(4).unwrap();
    for n in 1..=baseline.calls {for after in [false,true] {
        let (_,f,k,mut m)=fixture();m.fault=Some((n,after));let mut src=source(f,&k);
        let _=tx(&mut m,&mut src).discard_pending(4);m.fault=None;
        let unresolved=m.data.iter().any(|(key,v)|key.strip_prefix("reserve.").is_some_and(|id|m.data.get(&format!("complete.{id}"))!=Some(v)));
        if unresolved {
            let (_,f,k,_)=fixture();let mut src=source(f,&k);
            assert_eq!(tx(&mut m,&mut src).reserve_and_add(100,RecordKey::new(Kind::Credential,4),&[1]),Err(Error::UnresolvedWriter));
        }
    }}
}

#[test] fn exact_encoded_limits(){
    let (_,mut f,k,_)=fixture();
    f.revoked_fingerprints=(0u8..128).map(|n|[n;32]).collect();
    let encoded=f.canonical().unwrap();
    assert!(encoded.len()<8192);
    assert!(verify(&k.verifying_key(),&encoded,&sign(&k,encoded.clone())).is_ok());
    f.revoked_fingerprints.push([128;32]);assert_eq!(f.canonical(),Err(Error::Invalid));
    let overhead=frame(b"MirsaNativeRefresh/retained/v1/credential",&[&[],&[1;32],&[2;32]]).len();
    let mut c=Credential{bytes:vec![1;262144-overhead],fingerprint:[1;32],session:[2;32]};
    assert_eq!(c.canonical().unwrap().len(),262144);
    c.bytes.push(1);assert_eq!(c.canonical(),Err(Error::Invalid));
    c.bytes=vec![1;262144];assert_eq!(c.canonical(),Err(Error::Invalid));
    assert_eq!(verify(&k.verifying_key(),&vec![0;8193],&sign(&k,vec![0;8193])),Err(Error::Untrusted));
}
#[test] fn c_item_query_guards_are_explicit_source_only(){
    let c=include_str!("../platform/keychain.c");
    for function in ["mirsa_retained_add","mirsa_retained_read","mirsa_retained_delete"] {
        let body=c.split(&format!("int32_t {function}(")).nth(1).unwrap().split("\n}").next().unwrap();
        assert!(body.find("!mirsa_retained_item_key_valid(key)").unwrap()<body.find("query(group,key)").unwrap());
    }
    assert!(c.contains("query(group,NULL)"));
}

#[test] fn approved_old_fallback_requires_complete_established_unrevoked_old(){
    for invalid_new in 0..3 {
        let (mut s,f,k,mut m)=fixture();
        match invalid_new {
            0=>{s.commits.remove(&3);m.data.remove("commit.3");},
            1=>{s.commits.get_mut(&3).unwrap().1.signature=[0;64];},
            _=>{m.data.insert("commit.3".into(),vec![0]);}
        }
        let mut src=source(f,&k);assert_eq!(tx(&mut m,&mut src).selected_generation(&s),Ok(2));
    }
    for bad in 0..8 {
        let (mut s,mut f,k,mut m)=fixture();s.commits.remove(&3);m.data.remove("commit.3");
        match bad {
            0=>f.revoke_through=2,
            1=>f.revoked_fingerprints=vec![s.credentials[&2].fingerprint],
            2=>f.established_commit=[0;32],
            3=>{m.data.remove("anchor.2");},
            4=>{s.credentials.get_mut(&2).unwrap().bytes=vec![9];},
            5=>f.established_generation=1,
            6=>f.epoch=1,
            _=>f.established_generation=0,
        }
        f.signed=sign(&k,f.canonical().unwrap());let mut src=source(f,&k);
        assert!(tx(&mut m,&mut src).selected_generation(&s).is_err());
    }
}

#[cfg(target_os="linux")]
#[test] fn linux_real_flock_common_inode_exclusion_and_replacement(){
    use std::fs::{self,OpenOptions};
    use std::os::unix::fs::{MetadataExt,OpenOptionsExt,symlink};
    let dir=std::env::temp_dir().join(format!("mirsa-retained-flock-{}",std::process::id()));
    fs::create_dir(&dir).unwrap();let path=dir.join("lock");
    let file=OpenOptions::new().read(true).write(true).create_new(true).mode(0o600).open(&path).unwrap();
    let meta=file.metadata().unwrap();
    let owner=ownership::SharedOwner::open_existing(&path,meta.dev(),meta.ino()).unwrap();
    let owner2=ownership::SharedOwner::open_existing(&path,meta.dev(),meta.ino()).unwrap();
    let (_,f,k,mut m)=fixture();let mut src=source(f,&k);
    let (_,f,k,mut other)=fixture();let mut src2=source(f,&k);
    let tx=owner.enter_at(&path,&mut m,&mut src).unwrap();
    assert!(matches!(owner2.enter_at(&path,&mut other,&mut src2),Err(Error::Ownership)));
    drop(tx);drop(owner2.enter_at(&path,&mut other,&mut src2).unwrap());
    fs::rename(&path,dir.join("old")).unwrap();
    let replacement=OpenOptions::new().create_new(true).write(true).mode(0o600).open(&path).unwrap();
    assert!(matches!(owner.enter_at(&path,&mut m,&mut src),Err(Error::Ownership)));
    drop(replacement);fs::remove_file(&path).unwrap();symlink(dir.join("old"),&path).unwrap();
    assert!(ownership::SharedOwner::open_existing(&path,meta.dev(),meta.ino()).is_err());
    drop(file);drop(owner);drop(owner2);fs::remove_dir_all(&dir).unwrap();
}

#[test] fn cleanup_rejects_conflicting_established_authority_without_rolling_back_new(){
    for mutation in 0..4 {
        let (mut s,mut f,k,mut m)=fixture();
        match mutation {
            0=>f.established_generation=1,
            1=>f.established_commit=[0;32],
            2=>f.established_anchor=[0;32],
            _=>{
                let prior_commit=hash(&s.commits[&1].0.canonical());
                let prior_anchor=hash(&s.anchors[&1].0.canonical());
                let c=&mut s.commits.get_mut(&3).unwrap().0;
                c.prior=1;c.predecessor=prior_commit;
                let (c,p)=s.commits.get_mut(&3).unwrap();*p=sign(&k,c.canonical());
                f.commit=hash(&c.canonical());
                m.data.insert("commit.3".into(),stored_signed(&c.canonical(),p));
                let (a,p)=s.anchors.get_mut(&3).unwrap();
                a.predecessor_generation=1;a.predecessor_commit=hash(&s.commits[&1].0.canonical());
                a.predecessor_anchor=prior_anchor;a.commit=f.commit;
                *p=sign(&k,a.canonical());f.anchor=hash(&a.canonical());
                m.data.insert("anchor.3".into(),stored_signed(&a.canonical(),p));
            }
        }
        f.signed=sign(&k,f.canonical().unwrap());
        assert_eq!(authorize(&s,&f,&k.verifying_key(),7).unwrap().generation,3);
        let before=m.data.clone();let mut src=source(f,&k);
        assert!(tx(&mut m,&mut src).cleanup(&s).is_err());
        assert!(m.deletes.is_empty());assert_eq!(m.data,before);
    }
}
