use super::*;
use crate::tests::{fixture,Memory};
use crate::issued_journal::IssuedStorage;
use std::cell::RefCell;
use std::rc::Rc;
use std::sync::atomic::{AtomicU64,Ordering};
static NEXT:AtomicU64=AtomicU64::new(0);
struct Files {path:PathBuf,dir:Pin,root:Pin,fence:Pin,owner:ownership::SharedOwner,lock:PathBuf,journal:PathBuf,jpin:Pin}
impl Files {
    fn new()->Self {
        let path=std::env::temp_dir().join(format!("mirsa-local-{}-{}",std::process::id(),NEXT.fetch_add(1,Ordering::SeqCst)));
        std::fs::create_dir(&path).unwrap();
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&path,std::fs::Permissions::from_mode(0o700)).unwrap();
        let (_,f,k,_)=fixture();
        fn write(p:&Path,b:&[u8])->Pin{
            let mut f=OpenOptions::new().write(true).create_new(true).mode(0o600).open(p).unwrap();
            f.write_all(b).unwrap();f.sync_all().unwrap();Pin::of(&f).unwrap()
        }
        let root=write(&path.join("root"),k.verifying_key().as_bytes());
        let mut data=f.canonical().unwrap();data.extend_from_slice(&f.signed.signature);
        let fence=write(&path.join("accepted"),&data);
        let lock=path.join("owner");let lpin=write(&lock,&[]);
        let journal=path.join("journal");let jpin=write(&journal,&[]);
        let owner=ownership::SharedOwner::open_existing(&lock,lpin.dev,lpin.ino).unwrap();
        let dir=Pin::of(&File::open(&path).unwrap()).unwrap();
        Self{path,dir,root,fence,owner,lock,journal,jpin}
    }
    fn source(&self)->Result<LocalAuthority>{
        let guard=self.owner.lock_at(&self.lock)?;
        LocalAuthority::open_existing(&self.path,self.dir,self.root,self.fence,
            fixture().2.verifying_key().to_bytes(),fixture().1.context,7,&guard)
    }
    fn issued<S:ImmutableStorage>(&self,inner:S)->IssuedStorage<S>{
        IssuedStorage::disconnected(inner,&self.owner,&self.lock,&self.journal,self.jpin.dev,self.jpin.ino).unwrap()
    }
}
impl Drop for Files{fn drop(&mut self){let _=std::fs::remove_dir_all(&self.path);}}
#[derive(Clone)] struct Shared(Rc<RefCell<Memory>>,Rc<RefCell<bool>>);
impl Shared {
    fn new()->Self{Self(Rc::new(RefCell::new(fixture().3)),Rc::new(RefCell::new(false)))}
}
impl ImmutableStorage for Shared{
    fn read(&mut self,k:&str)->Result<Option<Vec<u8>>>{self.0.borrow_mut().read(k)}
    fn keys(&mut self)->Result<Vec<String>>{self.0.borrow_mut().keys()}
    fn add(&mut self,k:&str,b:&[u8])->Result<()>{
        if *self.1.borrow()&&k=="reserve.44"{return Err(Error::Storage);}
        self.0.borrow_mut().add(k,b)
    }
    fn delete(&mut self,k:&str)->Result<()>{
        if *self.1.borrow()&&k=="credential.2"{return Err(Error::Storage);}
        self.0.borrow_mut().delete(k)
    }
}
#[test] fn local_source_selects_new_and_explicit_old_without_autocommit(){
    let files=Files::new();let mut source=files.source().unwrap();
    let (mut s,_,_,m)=fixture();let mut store=files.issued(m);
    assert_eq!(store.transaction(&mut source).selected_generation(&s),Ok(3));
    s.commits.remove(&3);
    assert_eq!(store.transaction(&mut source).selected_generation(&s),Ok(2));
    // verified-but-uncommitted NEW must not become active.
    assert!(!s.commits.contains_key(&3));
}
#[test] fn tombstone_failure_or_readback_error_never_deletes(){
    for mode in [1,2] {
        let files=Files::new();let mut source=files.source().unwrap();source.fail_tombstone=mode;
        let mem=Shared::new();let mut store=files.issued(mem.clone());
        assert_eq!(store.transaction(&mut source).revoke_local(Revocation::Relationship),Err(Error::Storage));
        assert!(mem.0.borrow().deletes.is_empty());
        drop(store);
        let mut source=files.source().unwrap();let mut store=files.issued(mem);
        if mode==2 {
            assert_eq!(store.transaction(&mut source).selected_generation(&fixture().0),Err(Error::Revoked));
        } else {
            assert_eq!(store.transaction(&mut source).selected_generation(&fixture().0),Ok(3));
        }
    }
}
#[test] fn unlink_is_durable_across_restart_invalidates_stale_sources_and_blocks_recreation(){
    let files=Files::new();let mut first=files.source().unwrap();let mut stale=files.source().unwrap();
    let mem=Shared::new();let mut store=files.issued(mem.clone());
    store.transaction(&mut first).revoke_local(Revocation::Relationship).unwrap();
    assert_eq!(mem.0.borrow().deletes,vec!["credential.1","credential.2","credential.3"]);
    assert_eq!(store.transaction(&mut stale).selected_generation(&fixture().0),Err(Error::Revoked));
    assert_eq!(store.transaction(&mut stale).reserve_and_add(44,RecordKey::new(Kind::Credential,4),&[1]),Err(Error::Revoked));
    drop(store);
    let mut restarted=files.source().unwrap();let mut store=files.issued(mem);
    assert_eq!(store.transaction(&mut restarted).selected_generation(&fixture().0),Err(Error::Revoked));
    store.transaction(&mut restarted).revoke_local(Revocation::Relationship).unwrap();
}
#[test] fn partial_secret_deletion_stays_revoked_and_issued_error_bars_retry(){
    let files=Files::new();let mut source=files.source().unwrap();
    let mem=Shared::new();*mem.1.borrow_mut()=true;
    let mut store=files.issued(mem.clone());
    assert_eq!(store.transaction(&mut source).revoke_local(Revocation::Relationship),Err(Error::Storage));
    assert!(!mem.0.borrow().data.contains_key("credential.1"));
    assert!(mem.0.borrow().data.contains_key("credential.2"));
    assert_eq!(store.transaction(&mut source).selected_generation(&fixture().0),Err(Error::Revoked));
    drop(store);*mem.1.borrow_mut()=false;
    let mut source=files.source().unwrap();let mut store=files.issued(mem.clone());
    assert_eq!(store.transaction(&mut source).revoke_local(Revocation::Relationship),Err(Error::UnresolvedWriter));
    assert_eq!(store.transaction(&mut source).selected_generation(&fixture().0),Err(Error::Revoked));
}
#[test] fn unresolved_writer_prevents_tombstone_and_secret_deletion(){
    let files=Files::new();let mut source=files.source().unwrap();
    let mem=Shared::new();mem.0.borrow_mut().data.insert("reserve.9".into(),vec![1;32]);
    let mut store=files.issued(mem.clone());
    assert_eq!(store.transaction(&mut source).revoke_local(Revocation::Relationship),Err(Error::UnresolvedWriter));
    assert!(!files.path.join("revoke.t").exists());assert!(mem.0.borrow().deletes.is_empty());
    assert_eq!(store.transaction(&mut source).selected_generation(&fixture().0),Ok(3));
}
#[test] fn generation_revokes_never_resurrect_old_or_new(){
    for g in [2,3] {
        let files=Files::new();let mut source=files.source().unwrap();let mut store=files.issued(fixture().3);
        store.transaction(&mut source).revoke_local(Revocation::Generation(g)).unwrap();
        assert_eq!(store.transaction(&mut source).selected_generation(&fixture().0),Ok(if g==3{2}else{3}));
        let mut s=fixture().0;s.commits.remove(&3);
        if g==2 {assert_eq!(store.transaction(&mut source).selected_generation(&s),Err(Error::Revoked));}
        assert_eq!(store.transaction(&mut source).reserve_and_add(44,RecordKey::new(Kind::Credential,g),&[1]),Err(Error::Revoked));
        store.transaction(&mut source).revoke_local(Revocation::Generation(if g==3{2}else{3})).unwrap();
        assert!(store.transaction(&mut source).selected_generation(&fixture().0).is_err());
    }
}
#[test] fn missing_tampered_replaced_or_wrong_scope_root_fails_closed_without_reprovision(){
    for mode in 0..6 {
        let files=Files::new();let mut source=files.source().unwrap();
        match mode {
            0=>std::fs::remove_file(files.path.join("root")).unwrap(),
            1=>std::fs::write(files.path.join("root"),[7;32]).unwrap(),
            2=>{
                std::fs::rename(files.path.join("root"),files.path.join("oldroot")).unwrap();
                let mut f=OpenOptions::new().write(true).create_new(true).mode(0o600).open(files.path.join("root")).unwrap();
                f.write_all(fixture().2.verifying_key().as_bytes()).unwrap();
            },
            3=>{source.context.identity=[8;32];},
            4=>{use std::os::unix::fs::PermissionsExt;std::fs::set_permissions(&files.path,std::fs::Permissions::from_mode(0o755)).unwrap();},
            _=>{std::fs::remove_file(files.path.join("root")).unwrap();std::os::unix::fs::symlink("accepted",files.path.join("root")).unwrap();},
        }
        let mut store=files.issued(fixture().3);
        assert!(store.transaction(&mut source).selected_generation(&fixture().0).is_err());
        drop(store);
        if mode==0 {assert!(!files.path.join("root").exists());assert!(files.source().is_err());}
    }
}
#[test] fn replaced_namespace_bad_fence_and_torn_tombstone_fail_closed(){
    for mode in 0..4 {
        let files=Files::new();let mut source=files.source().unwrap();
        match mode {
            0=>{std::fs::write(files.path.join("accepted"),[0;80]).unwrap();},
            1=>{std::fs::write(files.path.join("revoke.t"),[0]).unwrap();
                use std::os::unix::fs::PermissionsExt;std::fs::set_permissions(files.path.join("revoke.t"),std::fs::Permissions::from_mode(0o600)).unwrap();},
            2=>{source.directory.ino+=1;},
            _=>{source.fence_pin.ino+=1;},
        }
        let mem=Shared::new();let mut store=files.issued(mem.clone());
        assert!(store.transaction(&mut source).selected_generation(&fixture().0).is_err());
        if mode==1 {assert!(store.transaction(&mut source).revoke_local(Revocation::Relationship).is_err());}
        assert!(mem.0.borrow().deletes.is_empty());
    }
}
#[test] fn local_source_rejects_different_owner_even_for_diagnostic_selection(){
    let a=Files::new();let b=Files::new();let mut source=a.source().unwrap();let mut store=b.issued(fixture().3);
    assert_eq!(store.transaction(&mut source).selected_generation(&fixture().0),Err(Error::Ownership));
    assert_eq!(store.transaction(&mut source).revoke_local(Revocation::Relationship),Err(Error::Ownership));
    assert_eq!(store.transaction(&mut source).discard_pending(9),Err(Error::Ownership));
}

#[test] fn outstanding_issued_call_prevents_first_tombstone_on_restart(){
    let files=Files::new();let mut source=files.source().unwrap();
    let mem=Shared::new();*mem.1.borrow_mut()=true;
    let mut store=files.issued(mem.clone());
    assert_eq!(store.transaction(&mut source).reserve_and_add(44,RecordKey::new(Kind::Credential,4),&[1]),Err(Error::Storage));
    drop(store);
    let mut source=files.source().unwrap();let mut store=files.issued(mem.clone());
    assert_eq!(store.transaction(&mut source).revoke_local(Revocation::Relationship),Err(Error::UnresolvedWriter));
    assert!(!files.path.join("revoke.t").exists());assert!(mem.0.borrow().deletes.is_empty());
    assert_eq!(store.transaction(&mut source).selected_generation(&fixture().0),Ok(3));
}
#[test] fn wrong_scope_or_tampered_accepted_authority_cannot_write_or_revoke(){
    for scope in [false,true] {
        let files=Files::new();let mut source=files.source().unwrap();
        if scope {source.context.relationship=[9;32];}
        else {std::fs::write(files.path.join("accepted"),[0;100]).unwrap();}
        let mem=Shared::new();let before=mem.0.borrow().data.clone();let mut store=files.issued(mem.clone());
        assert!(store.transaction(&mut source).revoke_local(Revocation::Relationship).is_err());
        assert!(store.transaction(&mut source).reserve_and_add(44,RecordKey::new(Kind::Credential,4),&[1]).is_err());
        assert!(!files.path.join("revoke.t").exists());assert_eq!(mem.0.borrow().data,before);
    }
}
#[test] fn namespace_replacement_invalidates_live_source_without_adopting_new_directory(){
    let files=Files::new();let mut source=files.source().unwrap();let mut store=files.issued(fixture().3);
    let old=files.path.with_extension("old");
    std::fs::rename(&files.path,&old).unwrap();
    std::fs::create_dir(&files.path).unwrap();
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(&files.path,std::fs::Permissions::from_mode(0o700)).unwrap();
    assert_eq!(store.transaction(&mut source).selected_generation(&fixture().0),Err(Error::Ownership));
    drop(store);std::fs::remove_dir_all(&old).unwrap();
}
