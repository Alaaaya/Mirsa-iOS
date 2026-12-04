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
pub(crate) struct IssueJournal {file:File,chain:Hash,sequence:u64,pending:bool,poisoned:bool}
impl IssueJournal {
    // Existing private inode is provisioned independently under the same native
    // owner as the transaction lock. Constructor is crate-private: neither a
    // path supplied by a producer nor a mutable app-group URL is authority.
    pub(crate) fn open_existing(path:&Path,dev:u64,ino:u64)->Result<Self>{
        let mut file=OpenOptions::new().read(true).append(true)
            .custom_flags(libc::O_NOFOLLOW|libc::O_CLOEXEC).open(path).map_err(|_|Error::Storage)?;
        let m=file.metadata().map_err(|_|Error::Storage)?;
        if !m.is_file()||m.dev()!=dev||m.ino()!=ino||m.nlink()!=1
            ||m.mode()&0o777!=0o600||m.uid()!=unsafe{libc::geteuid()}||m.len()>CAP as u64{return Err(Error::Ownership);}
        let mut bytes=Vec::new();(&mut file).take((CAP+1) as u64).read_to_end(&mut bytes).map_err(|_|Error::Storage)?;
        if bytes.len()>CAP||bytes.len()%RECORD!=0{return Err(Error::UnresolvedWriter);}
        let mut result=Self{file,chain:[0;32],sequence:0,pending:false,poisoned:false};
        let mut issued=[0;32];
        for record in bytes.chunks_exact(RECORD){
            let sequence=u64::from_be_bytes(record[1..9].try_into().unwrap());
            if sequence!=result.sequence.checked_add(1).ok_or(Error::Invalid)?
                ||record[9..41]!=result.chain||hash(&record[..73])!=record[73..105]{return Err(Error::UnresolvedWriter);}
            match record[0]{
                1 if !result.pending=>{result.pending=true;issued.copy_from_slice(&record[41..73]);},
                2 if result.pending&&record[41..73]==issued=>result.pending=false,
                _=>return Err(Error::UnresolvedWriter),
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
        self.file.sync_all().map_err(|_|Error::Storage)?;
        self.chain=hash(&record);self.sequence=sequence;self.poisoned=false;Ok(())
    }
    fn begin(&mut self,operation:Hash)->Result<()>{
        if self.pending{return Err(Error::UnresolvedWriter);}
        self.append(1,operation)?;self.pending=true;Ok(())
    }
    fn complete(&mut self,operation:Hash)->Result<()>{self.append(2,operation)?;self.pending=false;Ok(())}
}
// Crate-private wrapper enforces journal-before-service ordering for EVERY add
// and delete, including the first Security reservation itself. No recovery by
// inspecting service state can certify a still-issued request as finished.
pub(crate) struct IssuedStorage<S>{inner:S,journal:IssueJournal}
impl<S:ImmutableStorage> IssuedStorage<S>{
    pub(crate) fn disconnected(inner:S,journal:IssueJournal)->Self{Self{inner,journal}}
    fn mutate(&mut self,delete:bool,key:&str,value:&[u8])->Result<()>{
        let operation=hash(&frame(b"MirsaNativeRefresh/retained/v1/service-issue",&[&[delete as u8],key.as_bytes(),&hash(value)]));
        self.journal.begin(operation)?;
        let result=if delete{self.inner.delete(key)}else{self.inner.add(key,value)};
        // Even an error which happened before issuance is conservatively unknown.
        // Do not complete on OSStatus error, duplicate, panic or process death.
        result?;self.journal.complete(operation)
    }
}
impl<S:ImmutableStorage> ImmutableStorage for IssuedStorage<S>{
    fn read(&mut self,key:&str)->Result<Option<Vec<u8>>>{self.inner.read(key)}
    fn keys(&mut self)->Result<Vec<String>>{self.inner.keys()}
    fn add(&mut self,key:&str,value:&[u8])->Result<()>{self.mutate(false,key,value)}
    fn delete(&mut self,key:&str)->Result<()>{self.mutate(true,key,&[])}
}
#[cfg(test)] mod tests{
    use super::*;
    use crate::tests::Memory;
    fn file(label:&str)->(std::path::PathBuf,u64,u64){
        let p=std::env::temp_dir().join(format!("mirsa-issue-{}-{label}",std::process::id()));
        let f=OpenOptions::new().write(true).create_new(true).mode(0o600).open(&p).unwrap();
        let m=f.metadata().unwrap();(p,m.dev(),m.ino())
    }
    #[test] fn issue_is_durable_before_service_and_uncertain_result_blocks_restart(){
        let (p,d,i)=file("uncertain");let journal=IssueJournal::open_existing(&p,d,i).unwrap();
        let memory=Memory{fault:Some((1,true)),..Memory::default()};
        let mut storage=IssuedStorage::disconnected(memory,journal);
        assert_eq!(storage.add("commit.1",b"data"),Err(Error::Storage));
        assert_eq!(storage.inner.data.get("commit.1").unwrap(),b"data");
        drop(storage);
        let journal=IssueJournal::open_existing(&p,d,i).unwrap();assert!(journal.pending);
        let mut storage=IssuedStorage::disconnected(Memory::default(),journal);
        assert_eq!(storage.delete("commit.1"),Err(Error::UnresolvedWriter));
        assert_eq!(storage.inner.calls,0);drop(storage);std::fs::remove_file(p).unwrap();
    }
    #[test] fn completed_calls_reopen_and_torn_records_fail_closed(){
        let (p,d,i)=file("complete");let journal=IssueJournal::open_existing(&p,d,i).unwrap();
        let mut storage=IssuedStorage::disconnected(Memory::default(),journal);
        storage.add("commit.1",b"data").unwrap();storage.delete("commit.1").unwrap();drop(storage);
        let reopened=IssueJournal::open_existing(&p,d,i).unwrap();assert!(!reopened.pending);assert_eq!(reopened.sequence,4);drop(reopened);
        OpenOptions::new().append(true).open(&p).unwrap().write_all(b"torn").unwrap();
        assert!(matches!(IssueJournal::open_existing(&p,d,i),Err(Error::UnresolvedWriter)));
        std::fs::remove_file(p).unwrap();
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
        let journal=IssueJournal::open_existing(path,m.dev(),m.ino()).unwrap();
        let mut storage=IssuedStorage::disconnected(ExitStorage,journal);
        storage.add("commit.1",b"test-only").unwrap();panic!("must exit during issued mock call");
    }
    #[test] fn subprocess_exit_during_mock_service_call_leaves_durable_issue(){
        let (p,d,i)=file("child-exit");
        let status=std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact","issued_journal::tests::child_issued_without_return","--ignored"])
            .env("MIRSA_ISSUE_TEST_PATH",&p).status().unwrap();
        assert_eq!(status.code(),Some(73));
        let journal=IssueJournal::open_existing(&p,d,i).unwrap();assert!(journal.pending);
        let mut storage=IssuedStorage::disconnected(Memory::default(),journal);
        assert_eq!(storage.add("reserve.2",b"no"),Err(Error::UnresolvedWriter));
        assert_eq!(storage.inner.calls,0);drop(storage);std::fs::remove_file(p).unwrap();
    }

}
