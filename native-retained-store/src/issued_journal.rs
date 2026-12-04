//! Disconnected native write-ahead issue fence. This is protected local-file
//! provenance, NOT root/current-fence authority. Never wired to AppleStorage.
//! Before a potentially surviving service mutation, fsync its issue record.
//! A late return, service error, torn journal or missing completion bars mutation.
use super::*;
use std::fs::{File,OpenOptions};
use std::io::{Read,Write};
use std::os::unix::fs::{MetadataExt,OpenOptionsExt};
use std::path::Path;
const RECORD:usize=105;
const CAP:usize=1024*1024;
struct IssueJournal {file:File,chain:Hash,sequence:u64,pending:bool,poisoned:bool,
    #[cfg(test)] fail_completion_sync:bool,
}
impl IssueJournal {
    // Existing private inode is provisioned independently under the same native
    // owner as the transaction lock. Constructor is private: neither a
    // path supplied by a producer nor a mutable app-group URL is authority.
    fn open_existing(path:&Path,dev:u64,ino:u64,_owner:&ownership::Guard)->Result<Self>{
        let mut file=OpenOptions::new().read(true).append(true)
            .custom_flags(libc::O_NOFOLLOW|libc::O_CLOEXEC).open(path).map_err(|_|Error::Storage)?;
        let m=file.metadata().map_err(|_|Error::Storage)?;
        if !m.is_file()||m.dev()!=dev||m.ino()!=ino||m.nlink()!=1
            ||m.mode()&0o777!=0o600||m.uid()!=unsafe{libc::geteuid()}{return Err(Error::Ownership);}
        let mut bytes=Vec::new();(&mut file).take((CAP+1) as u64).read_to_end(&mut bytes).map_err(|_|Error::Storage)?;
        let mut result=Self{file,chain:[0;32],sequence:0,pending:false,poisoned:false,
            #[cfg(test)] fail_completion_sync:false,
        };
        if bytes.len()>CAP||bytes.len()%RECORD!=0 {result.poisoned=true;return Ok(result);}
        let mut issued=[0;32];
        for record in bytes.chunks_exact(RECORD){
            let sequence=u64::from_be_bytes(record[1..9].try_into().unwrap());
            if sequence!=result.sequence.checked_add(1).ok_or(Error::Invalid)?
                ||record[9..41]!=result.chain||hash(&record[..73])!=record[73..105]{result.poisoned=true;return Ok(result);}
            match record[0]{
                1 if !result.pending=>{result.pending=true;issued.copy_from_slice(&record[41..73]);},
                2 if result.pending&&record[41..73]==issued=>result.pending=false,
                _=>{result.poisoned=true;return Ok(result);},
            }
            result.sequence=sequence;result.chain=hash(record);
        }
        Ok(result)
    }
    fn append(&mut self,tag:u8,operation:Hash)->Result<()>{
        if self.poisoned{return Err(Error::UnresolvedWriter);}
        let sequence=self.sequence.checked_add(1).ok_or(Error::Invalid)?;
        if sequence> (CAP/RECORD) as u64{return Err(Error::Storage);}
        let mut record=Vec::with_capacity(RECORD);record.push(tag);
        record.extend_from_slice(&sequence.to_be_bytes());record.extend_from_slice(&self.chain);
        record.extend_from_slice(&operation);record.extend_from_slice(&hash(&record));
        self.poisoned=true;
        self.file.write_all(&record).map_err(|_|Error::Storage)?;
        // Test-only reported sync failure after bytes have reached the file.
        #[cfg(test)]
        if tag==2 && self.fail_completion_sync {return Err(Error::Storage);}
        self.file.sync_all().map_err(|_|Error::Storage)?;
        self.chain=hash(&record);self.sequence=sequence;self.poisoned=false;Ok(())
    }
    fn begin(&mut self,operation:Hash)->Result<()>{
        if self.pending{return Err(Error::UnresolvedWriter);}
        self.append(1,operation)?;self.pending=true;Ok(())
    }
    fn complete(&mut self,operation:Hash)->Result<()>{self.append(2,operation)?;self.pending=false;Ok(())}
}
// Only this outer wrapper can open/cache a journal. It is NOT ImmutableStorage,
// so it cannot be put into SharedOwner::enter_at under a second unrelated lock.
// No guard-release/reacquire API exists. Dropping it discards the entire cache.
pub(crate) struct IssuedStorage<S>{storage:JournalStorage<S>,guard:ownership::Guard}
// Fields and constructors stay private; callers can only borrow via transaction.
pub(crate) struct JournalStorage<S>{inner:S,journal:IssueJournal}
impl<S:ImmutableStorage> IssuedStorage<S>{
    pub(crate) fn disconnected(inner:S,owner:&ownership::SharedOwner,owner_path:&Path,
        journal_path:&Path,dev:u64,ino:u64)->Result<Self>{
        let guard=owner.lock_at(owner_path)?;
        let journal=IssueJournal::open_existing(journal_path,dev,ino,&guard)?;
        Ok(Self{storage:JournalStorage{inner,journal},guard})
    }
    pub(crate) fn transaction<'a,F:FenceSource>(&'a mut self,source:&'a mut F)
        ->Transaction<'a,JournalStorage<S>,F>{
        Transaction{storage:&mut self.storage,source,
            _guard:HeldOwner::Journal(&self.guard),poisoned:false}
    }
}
impl<S:ImmutableStorage> JournalStorage<S>{
    fn mutate(&mut self,delete:bool,key:&str,value:&[u8])->Result<()>{
        let operation=hash(&frame(b"MirsaNativeRefresh/retained/v1/service-issue",&[&[delete as u8],key.as_bytes(),&hash(value)]));
        self.journal.begin(operation)?;
        let result=if delete{self.inner.delete(key)}else{self.inner.add(key,value)};
        // Service error, panic or death before successful return never completes.
        // If success returned but completion sync fails, this live cache stays
        // poisoned. A valid complete record surviving restart discharges service
        // RPC uncertainty, NOT credential-commit/selection authority.
        result?;self.journal.complete(operation)
    }
}
impl<S:ImmutableStorage> ImmutableStorage for JournalStorage<S>{
    fn mutation_ready(&self)->Result<()>{
        if self.journal.pending||self.journal.poisoned {Err(Error::UnresolvedWriter)}else{Ok(())}
    }
    fn read(&mut self,key:&str)->Result<Option<Vec<u8>>>{self.inner.read(key)}
    fn keys(&mut self)->Result<Vec<String>>{self.inner.keys()}
    fn add(&mut self,key:&str,value:&[u8])->Result<()>{self.mutate(false,key,value)}
    fn delete(&mut self,key:&str)->Result<()>{self.mutate(true,key,&[])}
}
#[cfg(test)] mod tests{
    use super::*;
    use crate::tests::{Memory,fixture,source};
    struct Files {journal:std::path::PathBuf,lock:std::path::PathBuf,dev:u64,ino:u64,owner:ownership::SharedOwner}
    impl Files {
        fn new(label:&str)->Self{
            let base=std::env::temp_dir().join(format!("mirsa-issue-{}-{label}",std::process::id()));
            let lock=base.with_extension("lock");let journal=base.with_extension("journal");
            let l=OpenOptions::new().write(true).create_new(true).mode(0o600).open(&lock).unwrap();
            let lm=l.metadata().unwrap();
            let owner=ownership::SharedOwner::open_existing(&lock,lm.dev(),lm.ino()).unwrap();
            let f=OpenOptions::new().write(true).create_new(true).mode(0o600).open(&journal).unwrap();
            let m=f.metadata().unwrap();Self{journal,lock,dev:m.dev(),ino:m.ino(),owner}
        }
        fn open<S:ImmutableStorage>(&self,inner:S)->Result<IssuedStorage<S>>{
            IssuedStorage::disconnected(inner,&self.owner,&self.lock,&self.journal,self.dev,self.ino)
        }
        fn append(&self,bytes:&[u8]){
            let mut f=OpenOptions::new().append(true).open(&self.journal).unwrap();
            f.write_all(bytes).unwrap();f.sync_all().unwrap();
        }
    }
    impl Drop for Files {fn drop(&mut self){std::fs::remove_file(&self.journal).unwrap();std::fs::remove_file(&self.lock).unwrap();}}
    #[test] fn issue_is_durable_before_service_and_uncertain_result_blocks_restart(){
        let files=Files::new("uncertain");
        let memory=Memory{fault:Some((1,true)),..Memory::default()};
        let mut storage=files.open(memory).unwrap();
        assert_eq!(storage.storage.add("commit.1",b"data"),Err(Error::Storage));
        assert_eq!(storage.storage.inner.data.get("commit.1").unwrap(),b"data");
        drop(storage);
        let mut storage=files.open(Memory::default()).unwrap();assert!(storage.storage.journal.pending);
        assert_eq!(storage.storage.delete("commit.1"),Err(Error::UnresolvedWriter));
        assert_eq!(storage.storage.inner.calls,0);
    }
    #[test] fn completed_calls_reopen(){
        let files=Files::new("complete");let mut storage=files.open(Memory::default()).unwrap();
        storage.storage.add("commit.1",b"data").unwrap();storage.storage.delete("commit.1").unwrap();drop(storage);
        let reopened=files.open(Memory::default()).unwrap();
        assert!(!reopened.storage.journal.pending);assert!(!reopened.storage.journal.poisoned);
        assert_eq!(reopened.storage.journal.sequence,4);
    }
    #[test] fn malformed_reopen_is_diagnostic_only_not_empty_or_repaired(){
        for case in 0..5 {
            let files=Files::new(&format!("malformed-{case}"));
            let bytes=match case {
                0=>b"torn".to_vec(),
                1=>vec![0;RECORD],
                2|3=>{
                    let mut r=vec![0;RECORD];r[0]=if case==2 {2}else{1};
                    r[1..9].copy_from_slice(&1u64.to_be_bytes());
                    if case==3 {r[9]=9;} // invalid previous-chain with valid hash
                    let digest=hash(&r[..73]);r[73..].copy_from_slice(&digest);r
                },
                _=>vec![0;CAP+1],
            };
            files.append(&bytes);
            let (s,f,k,m)=fixture();let before=m.data.clone();
            let mut storage=files.open(m).unwrap();
            assert!(storage.storage.journal.poisoned);
            assert!(matches!(files.open(Memory::default()),Err(Error::Ownership)));
            let mut src=source(f,&k);
            assert_eq!(storage.transaction(&mut src).selected_generation(&s),Ok(3));
            assert_eq!(storage.transaction(&mut src).use_selected(),Err(Error::Unsupported));
            assert_eq!(storage.transaction(&mut src).cleanup(&s),Err(Error::UnresolvedWriter));
            assert_eq!(storage.transaction(&mut src).discard_pending(4),Err(Error::UnresolvedWriter));
            assert_eq!(storage.transaction(&mut src).reserve_and_add(9,RecordKey::new(Kind::Verified,4),b"x"),Err(Error::UnresolvedWriter));
            assert_eq!(storage.storage.inner.data,before);assert!(storage.storage.inner.deletes.is_empty());
            assert_eq!(std::fs::read(&files.journal).unwrap(),bytes);
        }
    }
    #[test] fn cache_owner_excludes_second_handle_and_plain_transactions_until_drop(){
        let files=Files::new("lifetime");
        let mut first=files.open(Memory::default()).unwrap();
        let lm=std::fs::metadata(&files.lock).unwrap();
        let independent=ownership::SharedOwner::open_existing(&files.lock,lm.dev(),lm.ino()).unwrap();
        assert!(matches!(IssuedStorage::disconnected(Memory::default(),&independent,&files.lock,
            &files.journal,files.dev,files.ino),Err(Error::Ownership)));
        // Even before/after a borrowed transaction the clean cache owns the lock.
        assert!(matches!(files.open(Memory::default()),Err(Error::Ownership)));
        let (_,f,k,mut m)=fixture();let mut src=source(f,&k);
        assert!(matches!(files.owner.enter_at(&files.lock,&mut m,&mut src),Err(Error::Ownership)));
        assert_eq!(first.transaction(&mut src).use_selected(),Err(Error::Unsupported));
        assert!(matches!(files.open(Memory::default()),Err(Error::Ownership)));
        first.storage.inner.fault=Some((1,true));
        assert_eq!(first.storage.add("commit.1",b"data"),Err(Error::Storage));
        drop(first); // cache cannot survive release
        let mut next=files.open(Memory::default()).unwrap();
        assert!(next.storage.journal.pending);
        assert_eq!(next.storage.add("credential.2",b"no"),Err(Error::UnresolvedWriter));
        assert_eq!(next.storage.inner.calls,0);
        drop(next);
        let tx=files.owner.enter_at(&files.lock,&mut m,&mut src).unwrap();
        // Journal replay cannot begin while a normal transaction owns the inode.
        assert!(matches!(files.open(Memory::default()),Err(Error::Ownership)));
        drop(tx);drop(files.open(Memory::default()).unwrap());
    }
    #[test] fn completion_sync_error_is_live_poison_but_surviving_complete_discharges_rpc_only(){
        let files=Files::new("sync-error");let mut storage=files.open(Memory::default()).unwrap();
        storage.storage.journal.fail_completion_sync=true;
        assert_eq!(storage.storage.add("commit.1",b"data"),Err(Error::Storage));
        assert_eq!(storage.storage.inner.data.get("commit.1").unwrap(),b"data");
        assert!(storage.storage.journal.poisoned);
        assert_eq!(storage.storage.add("commit.2",b"no"),Err(Error::UnresolvedWriter));
        // Simulate complete bytes surviving a reported completion-sync error.
        // This is not a claim of a physical disk failure or power-loss test.
        storage.storage.journal.file.sync_all().unwrap();drop(storage);
        let (s,f,k,m)=fixture();let mut src=source(f,&k);
        let mut reopened=files.open(m).unwrap();
        assert_eq!(reopened.storage.mutation_ready(),Ok(()));
        // A journal completion cannot authorize a credential or actual use.
        assert_eq!(reopened.transaction(&mut src).use_selected(),Err(Error::Unsupported));
        assert_eq!(reopened.transaction(&mut src).selected_generation(&s),Ok(3));
    }
    #[test] #[ignore] fn child_issued_without_return(){
        struct ExitStorage;
        impl ImmutableStorage for ExitStorage {
            fn read(&mut self,_:&str)->Result<Option<Vec<u8>>>{Err(Error::Unsupported)}
            fn keys(&mut self)->Result<Vec<String>>{Err(Error::Unsupported)}
            fn add(&mut self,_:&str,_:&[u8])->Result<()>{std::process::exit(73)}
            fn delete(&mut self,_:&str)->Result<()>{std::process::exit(73)}
        }
        let path=std::env::var_os("MIRSA_ISSUE_TEST_PATH").expect("test-only subprocess");
        let path=Path::new(&path);let m=std::fs::metadata(path).unwrap();
        let lock=std::env::var_os("MIRSA_ISSUE_TEST_LOCK").unwrap();let lock=Path::new(&lock);
        let lm=std::fs::metadata(lock).unwrap();
        let owner=ownership::SharedOwner::open_existing(lock,lm.dev(),lm.ino()).unwrap();
        let mut storage=IssuedStorage::disconnected(ExitStorage,&owner,lock,path,m.dev(),m.ino()).unwrap();
        storage.storage.add("commit.1",b"test-only").unwrap();panic!("must exit during issued mock call");
    }
    #[test] fn subprocess_exit_during_mock_service_call_leaves_durable_issue(){
        let files=Files::new("child-exit");
        let status=std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact","issued_journal::tests::child_issued_without_return","--ignored"])
            .env("MIRSA_ISSUE_TEST_PATH",&files.journal).env("MIRSA_ISSUE_TEST_LOCK",&files.lock).status().unwrap();
        assert_eq!(status.code(),Some(73));
        let mut storage=files.open(Memory::default()).unwrap();assert!(storage.storage.journal.pending);
        assert_eq!(storage.storage.add("reserve.2",b"no"),Err(Error::UnresolvedWriter));
        assert_eq!(storage.storage.inner.calls,0);
    }
    #[test] fn ownership_and_diagnostic_source_guards(){
        let journal=include_str!("issued_journal.rs").split("#[cfg(test)] mod tests").next().unwrap();let lib=include_str!("lib.rs");
        assert!(journal.contains("struct IssueJournal {"));
        assert!(!journal.contains("pub(crate) struct IssueJournal {"));
        let constructor=journal.split("fn disconnected(").nth(1).unwrap().split("pub(crate) fn transaction").next().unwrap();
        assert!(constructor.find("owner.lock_at(owner_path)?").unwrap()<constructor.find("IssueJournal::open_existing").unwrap());
        assert!(journal.contains("_guard:HeldOwner::Journal(&self.guard)"));
        assert!(!journal.contains("ImmutableStorage for IssuedStorage"));
        assert!(lib.contains("self.storage.mutation_ready()?;"));
        assert!(lib.contains("pub fn use_selected(&mut self)->Result<()> {Err(Error::Unsupported)}"));
        let apple=include_str!("apple.rs");
        assert!(!apple.contains("IssuedStorage"));
        assert!(!lib.contains("impl FenceSource for"));
    }
}
