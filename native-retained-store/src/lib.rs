//! Disconnected native source. No production registration, FFI export or constructor.
//! Credential tests use memory only; Linux ownership and journal tests use disposable files.
use ed25519_dalek::{Signature, VerifyingKey};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
pub type Hash = [u8; 32];
#[derive(Debug, PartialEq, Eq)]
pub enum Error { Invalid, Untrusted, Conflict, Rollback, UnresolvedWriter, Storage, Ownership, Revoked, Unsupported }
pub type Result<T> = std::result::Result<T, Error>;
fn frame(domain: &[u8], parts: &[&[u8]]) -> Vec<u8> {
    let mut out = Vec::new();
    for p in std::iter::once(&domain).chain(parts.iter()) {
        out.extend_from_slice(&(p.len() as u64).to_be_bytes()); out.extend_from_slice(p);
    }
    out
}
pub fn hash(bytes: &[u8]) -> Hash { Sha256::digest(bytes).into() }
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Context { pub relationship: Hash, pub identity: Hash, pub policy: Hash }
impl Context { fn fields(&self) -> [&[u8];3] { [&self.relationship,&self.identity,&self.policy] } }
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Commit {
    pub generation: u64, pub prior: u64, pub session: Hash,
    pub credential: Hash, pub verified: Hash, pub predecessor: Hash,
    pub context: Context,
}
impl Commit {
    pub fn canonical(&self) -> Vec<u8> {
        frame(b"MirsaNativeRefresh/retained/v1/commit", &[
            &self.generation.to_be_bytes(), &self.prior.to_be_bytes(), &self.session,
            &self.credential, &self.verified, &self.predecessor,
            self.context.fields()[0],self.context.fields()[1],self.context.fields()[2]])
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Anchor {
    pub generation: u64, pub predecessor_generation: u64,
    pub commit: Hash, pub predecessor_commit: Hash, pub predecessor_anchor: Hash,
    pub session: Hash, pub context: Context,
}
impl Anchor {
    pub fn canonical(&self) -> Vec<u8> {
        frame(b"MirsaNativeRefresh/retained/v1/anchor", &[
            &self.generation.to_be_bytes(), &self.predecessor_generation.to_be_bytes(),
            &self.commit,&self.predecessor_commit,&self.predecessor_anchor,&self.session,
            &self.context.relationship,&self.context.identity,&self.context.policy])
    }
}
// Signature is verified against independently provisioned protected root key.
// Key provisioning is intentionally NOT inferred from stored records or digests.
#[derive(Clone)]
pub struct Signed { pub bytes: Vec<u8>, pub signature: [u8;64] }
fn verify(key: &VerifyingKey, bytes: &[u8], signed: &Signed) -> Result<()> {
    if signed.bytes != bytes || bytes.len() > 8192 { return Err(Error::Untrusted); }
    key.verify_strict(bytes, &Signature::from_bytes(&signed.signature)).map_err(|_|Error::Untrusted)
}
// Authenticated accepted-state fence, never "max record wins". No default root.
// The disconnected local provider uses the approved private-namespace trust
// boundary. It does NOT promise survival of arbitrary local snapshot rollback.
pub struct Fence {
    pub epoch: u64, pub generation: u64, pub commit: Hash, pub anchor: Hash,
    pub revoke_through: u64, pub revoked_fingerprints: Vec<Hash>,
    // Explicit authenticated last-established OLD, never guessed from max(g-1).
    pub established_generation:u64, pub established_commit:Hash, pub established_anchor:Hash,
    pub context: Context, pub signed: Signed,
}
impl Fence {
    pub fn canonical(&self) -> Result<Vec<u8>> {
        if self.epoch == 0 || self.generation == 0 || self.revoked_fingerprints.len()>128
            || self.revoked_fingerprints.windows(2).any(|x|x[0]>=x[1]) { return Err(Error::Invalid); }
        let revoked: Vec<u8> = self.revoked_fingerprints.iter().flatten().copied().collect();
        Ok(frame(b"MirsaNativeRefresh/retained/v1/fence", &[
            &self.epoch.to_be_bytes(),&self.generation.to_be_bytes(),&self.commit,&self.anchor,
            &self.revoke_through.to_be_bytes(),&revoked,&self.context.relationship,
            &self.context.identity,&self.context.policy,
            &self.established_generation.to_be_bytes(),&self.established_commit,&self.established_anchor]))
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Credential { pub bytes: Vec<u8>, pub fingerprint: Hash, pub session: Hash }
impl Credential {
    pub fn canonical(&self) -> Result<Vec<u8>> {
        if self.bytes.is_empty() || self.bytes.len()>262144 { return Err(Error::Invalid); }
        let encoded=frame(b"MirsaNativeRefresh/retained/v1/credential", &[&self.bytes,&self.fingerprint,&self.session]);
        if encoded.len()>262144 {return Err(Error::Invalid);}
        Ok(encoded)
    }
    pub fn verified(&self, context: &Context) -> Result<Hash> {
        Ok(hash(&frame(b"MirsaNativeRefresh/retained/v1/verified",&[
            &hash(&self.canonical()?),&self.session,&context.relationship,&context.identity,&context.policy])))
    }
}
pub struct Snapshot {
    pub commits: BTreeMap<u64,(Commit,Signed)>,
    pub anchors: BTreeMap<u64,(Anchor,Signed)>,
    pub credentials: BTreeMap<u64,Credential>,
}
// A caller cannot construct Authorized. It comes only from strict signature and
// exact authenticated-fence validation; rollback floor is held by Source below.
struct Authorized { generation:u64, old:u64 }
fn authorize(s:&Snapshot, f:&Fence, root:&VerifyingKey, floor:u64) -> Result<Authorized> {
    if f.epoch<floor { return Err(Error::Rollback); }
    verify(root,&f.canonical()?,&f.signed)?;
    if s.commits.keys().any(|g|*g>f.generation) || s.anchors.keys().any(|g|*g>f.generation) {
        return Err(Error::Conflict);
    }
    let (c,proof)=s.commits.get(&f.generation).ok_or(Error::Invalid)?;
    verify(root,&c.canonical(),proof)?;
    if hash(&c.canonical())!=f.commit || c.context!=f.context || c.generation!=f.generation
       || c.prior>=c.generation || c.session==[0;32] {return Err(Error::Invalid);}
    validate_generation(s,c.generation,root)?;
    let cred=s.credentials.get(&c.generation).ok_or(Error::Invalid)?;
    if c.generation<=f.revoke_through || f.revoked_fingerprints.contains(&cred.fingerprint) {return Err(Error::Revoked);}
    // A missing/failed current anchor NEVER rolls back valid commit selection.
    // Its digest is only a cleanup authorization commitment, checked separately.
    Ok(Authorized{generation:c.generation,old:c.prior})
}
fn established_old(s:&Snapshot,f:&Fence,root:&VerifyingKey)->Result<Authorized>{
    let g=f.established_generation;
    if g==0||g>=f.generation{return Err(Error::Invalid);}
    validate_generation(s,g,root)?;
    let (c,_)=s.commits.get(&g).ok_or(Error::Invalid)?;
    let (a,p)=s.anchors.get(&g).ok_or(Error::Invalid)?;
    verify(root,&a.canonical(),p)?;
    if hash(&c.canonical())!=f.established_commit || hash(&a.canonical())!=f.established_anchor
        || c.context!=f.context || a.context!=f.context || a.generation!=g || a.commit!=f.established_commit
        || a.session!=c.session || a.predecessor_generation!=c.prior || a.predecessor_commit!=c.predecessor {
        return Err(Error::Invalid);
    }
    let credential=&s.credentials[&g];
    if g<=f.revoke_through||f.revoked_fingerprints.contains(&credential.fingerprint){return Err(Error::Revoked);}
    Ok(Authorized{generation:g,old:c.prior})
}
fn validate_generation(s:&Snapshot,g:u64,root:&VerifyingKey)->Result<()> {
    let (c,p)=s.commits.get(&g).ok_or(Error::Invalid)?;
    verify(root,&c.canonical(),p)?;
    let cred=s.credentials.get(&g).ok_or(Error::Invalid)?;
    if c.generation!=g || c.prior>=g || c.session==[0;32]
        || hash(&cred.canonical()?)!=c.credential || cred.session!=c.session
        || cred.verified(&c.context)?!=c.verified {return Err(Error::Invalid);}
    Ok(())
}
fn cleanup_authorized(s:&Snapshot,f:&Fence,root:&VerifyingKey,a:&Authorized)->Result<()> {
    let (c,_)=s.commits.get(&a.generation).ok_or(Error::Invalid)?;
    let (anchor,proof)=s.anchors.get(&a.generation).ok_or(Error::Invalid)?;
    verify(root,&anchor.canonical(),proof)?;
    if hash(&anchor.canonical())!=f.anchor || anchor.context!=f.context || anchor.generation!=a.generation
       || anchor.predecessor_generation!=a.old || anchor.commit!=f.commit || anchor.session!=c.session
       || anchor.predecessor_commit!=c.predecessor {return Err(Error::Invalid);}
    // Retention authority must agree before any delete. This restriction is
    // deliberately cleanup-only: valid committed NEW selection is independent.
    if a.old!=f.established_generation {return Err(Error::Conflict);}
    if a.old>0 && (c.predecessor!=f.established_commit
        || anchor.predecessor_commit!=f.established_commit
        || anchor.predecessor_anchor!=f.established_anchor) {return Err(Error::Conflict);}
    if a.old==0 && (f.established_commit!=[0;32] || f.established_anchor!=[0;32]) {return Err(Error::Conflict);}
    if a.old>0 {
        let (old,oldproof)=s.commits.get(&a.old).ok_or(Error::Invalid)?;
        let (previous,previousproof)=s.anchors.get(&a.old).ok_or(Error::Invalid)?;
        verify(root,&old.canonical(),oldproof)?;
        validate_generation(s,a.old,root)?;
        verify(root,&previous.canonical(),previousproof)?;
        if old.generation!=a.old || old.context!=f.context || previous.context!=f.context
           || previous.generation!=a.old || previous.commit!=hash(&old.canonical())
           || previous.session!=old.session || previous.predecessor_generation!=old.prior
           || previous.predecessor_commit!=old.predecessor
           || hash(&old.canonical())!=anchor.predecessor_commit
           || hash(&previous.canonical())!=anchor.predecessor_anchor {return Err(Error::Invalid);}
    } else if anchor.predecessor_commit!=[0;32] || anchor.predecessor_anchor!=[0;32] {return Err(Error::Invalid);}
    Ok(())
}
// Synchronous adapter contract: return means no API call owned by this process
// remains outstanding. An uncertain platform result is still an error and leaves
// reservation unfinished. No async task may borrow/drop the exclusive guard.

#[derive(Clone,Copy,Debug,PartialEq,Eq)]
pub enum Kind {Commit,Credential,Verified,Anchor}
impl Kind {fn label(self)->&'static str {match self {Self::Commit=>"commit",Self::Credential=>"credential",Self::Verified=>"verified",Self::Anchor=>"anchor"}}}
#[derive(Clone,Copy,Debug,PartialEq,Eq)]
pub struct RecordKey {kind:Kind,generation:u64}
impl RecordKey {
    pub fn new(kind:Kind,generation:u64)->Self{Self{kind,generation}}
    pub fn name(self)->String{format!("{}.{}",self.kind.label(),self.generation)}
    fn parse(s:&str)->Result<Self>{
        let (k,n)=s.split_once('.').ok_or(Error::Invalid)?;
        let kind=match k {"commit"=>Kind::Commit,"credential"=>Kind::Credential,"verified"=>Kind::Verified,"anchor"=>Kind::Anchor,_=>return Err(Error::Invalid)};
        let generation=n.parse::<u64>().map_err(|_|Error::Invalid)?;
        let result=Self{kind,generation};
        if generation==0 || result.name()!=s {return Err(Error::Invalid);}
        Ok(result)
    }
}
fn stored_signed(bytes:&[u8],proof:&Signed)->Vec<u8>{
    frame(b"MirsaNativeRefresh/retained/v1/signed-storage",&[bytes,&proof.signature])
}

pub trait ImmutableStorage {
    // Read-only diagnostic adapters may deny ALL transaction mutation/GC.
    fn mutation_ready(&self)->Result<()> {Ok(())}
    fn read(&mut self,key:&str)->Result<Option<Vec<u8>>>;
    fn add(&mut self,key:&str,value:&[u8])->Result<()>;
    fn delete(&mut self,key:&str)->Result<()>;
    fn keys(&mut self)->Result<Vec<String>>;
}
pub trait FenceSource {
    // Must check protected current epoch, snapshot provenance and outstanding
    // process reservations, never reconstruct trust from user-supplied max g.
    fn current(&mut self)->Result<Fence>;
    fn owner_matches(&self,_guard:&ownership::Guard)->Result<()> {Ok(())}
    fn live(&mut self,_generation:u64,_fingerprint:Hash)->Result<()> {Ok(())}
    fn writable(&mut self,_generation:u64)->Result<()> {Ok(())}
    fn revoke(&mut self,_scope:&Revocation)->Result<()> {Err(Error::Unsupported)}
    fn root(&self)->VerifyingKey;
    fn minimum_epoch(&self)->u64;
}
// Transactions either own a SharedOwner guard or borrow the journal cache's
// retained guard. No app/Intent/import entrypoint is registered.
#[allow(dead_code)]
enum HeldOwner<'a> { Owned(ownership::Guard), Journal(&'a ownership::Guard) }
pub struct Transaction<'a,S:ImmutableStorage,F:FenceSource>{
    storage:&'a mut S, source:&'a mut F, _guard:HeldOwner<'a>,
    poisoned:bool,
}
#[derive(Clone,Debug,PartialEq,Eq)]
pub enum Revocation { Relationship, Generation(u64) }
impl<'a,S:ImmutableStorage,F:FenceSource> Transaction<'a,S,F> {
    fn source_owner(&self)->Result<()> {
        let guard=match &self._guard {HeldOwner::Owned(g)=>g,HeldOwner::Journal(g)=>g};
        self.source.owner_matches(guard)
    }
    // One owner covers durable/read-back tombstone BEFORE any secret deletion.
    // No unresolved service writer may race the tombstone or late-recreate data.
    pub fn revoke_local(&mut self,scope:Revocation)->Result<()> {
        if self.poisoned {return Err(Error::UnresolvedWriter);}
        self.source_owner()?;
        self.no_unresolved()?;
        self.source.revoke(&scope)?;
        // Scope affects authorization first. Delete every retained secret for a
        // relationship revoke, or just target g.
        let mut removals=Vec::new();
        for key in self.storage.keys()? {
            if key.starts_with("credential.") {
                let parsed=RecordKey::parse(&key)?;
                if !matches!(scope,Revocation::Generation(g) if g!=parsed.generation) {
                    removals.push(key);
                }
            }
        }
        for key in removals {self.journaled_delete(&key)?;}
        Ok(())
    }
    fn no_unresolved(&mut self)->Result<()> {
        self.storage.mutation_ready()?;
        for key in self.storage.keys()? {
            if let Some(id)=key.strip_prefix("reserve.") {
                let id=id.parse::<u64>().map_err(|_|Error::UnresolvedWriter)?;
                if id==0 || key!=format!("reserve.{id}") {return Err(Error::UnresolvedWriter);}
                let payload=self.storage.read(&key)?.ok_or(Error::UnresolvedWriter)?;
                if payload.len()!=32 || self.storage.read(&format!("complete.{id}"))?.as_deref()!=Some(payload.as_slice()) {
                    return Err(Error::UnresolvedWriter);
                }
            } else if let Some(id)=key.strip_prefix("complete.") {
                let n=id.parse::<u64>().map_err(|_|Error::UnresolvedWriter)?;
                if n==0 || key!=format!("complete.{n}") || self.storage.read(&format!("reserve.{n}"))?.is_none() {
                    return Err(Error::UnresolvedWriter);
                }
            }
        }
        Ok(())
    }
    // Operation IDs are distinct from generation IDs. Reservations survive forever;
    // malformed/outstanding IDs block all new writes and pending/history deletion.
    pub fn reserve_and_add(&mut self,operation:u64,key:RecordKey,value:&[u8])->Result<()> {
        if self.poisoned || operation==0 || key.generation==0 || value.len()>262144 {return Err(Error::Invalid);}
        self.source_owner()?;
        self.no_unresolved()?;
        self.source.writable(key.generation)?;
        let name=key.name();
        let reserve=format!("reserve.{operation}");
        let payload=hash(&frame(b"MirsaNativeRefresh/retained/v1/reservation", &[name.as_bytes(),value]));
        self.poisoned=true;
        self.storage.add(&reserve,&payload)?;
        if self.storage.read(&reserve)?.as_deref()!=Some(&payload[..]) {return Err(Error::Conflict);}
        self.storage.add(&format!("issued.{name}"),&payload)?;
        if self.storage.read(&format!("issued.{name}"))?.as_deref()!=Some(&payload[..]) {return Err(Error::Conflict);}
        self.storage.add(&name,value)?;
        if self.storage.read(&name)?.as_deref()!=Some(value) {return Err(Error::Conflict);}
        self.storage.add(&format!("complete.{operation}"),&payload)?;
        if self.storage.read(&format!("complete.{operation}"))?.as_deref()!=Some(&payload[..]) {return Err(Error::Conflict);}
        self.poisoned=false;
        Ok(())
    }
    fn next_operation(&mut self)->Result<u64> {
        let mut maximum=0;
        for key in self.storage.keys()? {
            if let Some(id)=key.strip_prefix("reserve.") {
                maximum=maximum.max(id.parse::<u64>().map_err(|_|Error::UnresolvedWriter)?);
            }
        }
        maximum.checked_add(1).ok_or(Error::Invalid)
    }
    fn journaled_delete(&mut self,key:&str)->Result<()> {
        self.no_unresolved()?;
        let operation=self.next_operation()?;
        let payload=hash(&frame(b"MirsaNativeRefresh/retained/v1/delete-reservation",&[key.as_bytes()]));
        self.poisoned=true;
        self.storage.add(&format!("reserve.{operation}"),&payload)?;
        if self.storage.read(&format!("reserve.{operation}"))?.as_deref()!=Some(&payload[..]) {return Err(Error::Conflict);}
        self.storage.delete(key)?;
        if self.storage.read(key)?.is_some(){return Err(Error::Conflict);}
        self.storage.add(&format!("complete.{operation}"),&payload)?;
        if self.storage.read(&format!("complete.{operation}"))?.as_deref()!=Some(&payload[..]) {return Err(Error::Conflict);}
        self.poisoned=false;
        Ok(())
    }
    fn persisted(&mut self,s:&Snapshot,g:u64)->Result<()> {
        let (c,proof)=s.commits.get(&g).ok_or(Error::Invalid)?;
        let cred=s.credentials.get(&g).ok_or(Error::Invalid)?;
        let records=[(RecordKey::new(Kind::Commit,g),stored_signed(&c.canonical(),proof)),
                     (RecordKey::new(Kind::Credential,g),cred.canonical()?),
                     (RecordKey::new(Kind::Verified,g),c.verified.to_vec())];
        for (key,bytes) in records {
            if self.storage.read(&key.name())?.as_deref()!=Some(bytes.as_slice()) {return Err(Error::Invalid);}
        }
        Ok(())
    }
    // Selection is diagnostic; exposes only generation, NOT raw credential or use
    // capability. Outstanding mutation does not suppress an independently signed,
    // currently fenced, exact persisted committed outcome. It still bars mutation.
    pub fn selected_generation(&mut self,s:&Snapshot)->Result<u64> {
        self.source_owner()?;
        let f=self.source.current()?;
        let root=self.source.root();
        // Fence authentication/rollback/conflicts are not candidate failures and
        // may NEVER trigger fallback to an older credential.
        if f.epoch<self.source.minimum_epoch(){return Err(Error::Rollback);}
        verify(&root,&f.canonical()?,&f.signed)?;
        if s.commits.keys().chain(s.anchors.keys()).any(|g|*g>f.generation){return Err(Error::Conflict);}
        match authorize(s,&f,&root,self.source.minimum_epoch()) {
            Ok(a)=>match self.persisted(s,a.generation) {
                Ok(())=>match self.source.live(a.generation,s.credentials[&a.generation].fingerprint) {
                    Ok(())=>return Ok(a.generation),
                    Err(Error::Revoked)=>{},
                    Err(e)=>return Err(e),
                },
                Err(Error::Invalid)=>{},
                Err(e)=>return Err(e),
            },
            Err(Error::Invalid|Error::Untrusted|Error::Revoked)=>{},
            Err(e)=>return Err(e),
        }
        let old=established_old(s,&f,&root)?;
        self.source.live(old.generation,s.credentials[&old.generation].fingerprint)?;
        self.persisted(s,old.generation)?;
        let (anchor,proof)=s.anchors.get(&old.generation).ok_or(Error::Invalid)?;
        if self.storage.read(&RecordKey::new(Kind::Anchor,old.generation).name())?.as_deref()
            !=Some(stored_signed(&anchor.canonical(),proof).as_slice()){return Err(Error::Invalid);}
        Ok(old.generation)
    }
    // Actual signing/use is deliberately unavailable until an owner-confined
    // concrete synchronous signing operation exists. No arbitrary callback can
    // export credentials or spawn work after dropping this guard.
    pub fn use_selected(&mut self)->Result<()> {Err(Error::Unsupported)}
    pub fn cleanup(&mut self,s:&Snapshot)->Result<()> {
        if self.poisoned {return Err(Error::UnresolvedWriter);}
        self.no_unresolved()?;
        self.source_owner()?;
        let f=self.source.current()?; let root=self.source.root();
        let a=authorize(s,&f,&root,self.source.minimum_epoch())?;
        cleanup_authorized(s,&f,&root,&a)?;
        // The signed anchor must also exist as exact persisted readback bytes.
        self.persisted(s,a.generation)?;
        if a.old>0 {
            self.persisted(s,a.old)?;
            let (prior_anchor,prior_proof)=s.anchors.get(&a.old).ok_or(Error::Invalid)?;
            let bytes=stored_signed(&prior_anchor.canonical(),prior_proof);
            if self.storage.read(&RecordKey::new(Kind::Anchor,a.old).name())?.as_deref()!=Some(bytes.as_slice()){return Err(Error::Invalid);}
        }
        let (anchor_record,proof)=s.anchors.get(&a.generation).ok_or(Error::Invalid)?;
        let anchor=stored_signed(&anchor_record.canonical(),proof);
        if self.storage.read(&RecordKey::new(Kind::Anchor,a.generation).name())?.as_deref()!=Some(anchor.as_slice()) {return Err(Error::Invalid);}
        let keys=self.storage.keys()?;
        // Only explicitly parsed generation history, never reservations, fences,
        // revoke/fingerprint evidence, current or established prior generation.
        let mut removals=Vec::new();
        // Validate complete cleanup plan before the first delete. Canonical key
        // parsing and identical namespace apply to writes, reads and cleanup.
        for kind in [Kind::Commit,Kind::Verified,Kind::Credential,Kind::Anchor] {
            for key in &keys {
                if key.starts_with(&format!("{}.",kind.label())) {
                    let parsed=RecordKey::parse(key)?;
                    if parsed.generation<a.generation && parsed.generation!=a.old {removals.push(key.clone());}
                }
            }
        }
        for key in removals {self.journaled_delete(&key)?;}
        Ok(())
    }
    pub fn discard_pending(&mut self,id:u64)->Result<()> {
        self.source_owner()?;
        if self.poisoned {return Err(Error::UnresolvedWriter);}
        self.no_unresolved()?;
        if self.storage.read(&RecordKey::new(Kind::Commit,id).name())?.is_some(){return Err(Error::Conflict);}
        // Same guard from absence check through deletes. Unresolved reservations
        // blocked above, so issued writes must not race this operation.
        self.journaled_delete(&RecordKey::new(Kind::Verified,id).name())?;
        self.journaled_delete(&RecordKey::new(Kind::Credential,id).name())
    }
}
pub mod ownership {
    use super::*;
    use std::fs::{File,OpenOptions};
    use std::os::unix::{fs::{MetadataExt,OpenOptionsExt},io::AsRawFd};
    use std::path::Path;
    pub struct SharedOwner { file:File, device:u64, inode:u64 }
    pub struct Guard { pub(super) file:Option<File> }
    impl Drop for Guard {fn drop(&mut self){if let Some(file)=&self.file {unsafe{libc::flock(file.as_raw_fd(),libc::LOCK_UN);}}}}
    impl SharedOwner {
        // Provisioned exact private lock path and dev/inode are independent
        // prerequisites. NEVER O_CREAT/unlink/replace, no Documents/shared URL.
        pub fn open_existing(path:&Path,device:u64,inode:u64)->Result<Self>{
            let file=OpenOptions::new().read(true).write(true)
                .custom_flags(libc::O_NOFOLLOW|libc::O_CLOEXEC).open(path).map_err(|_|Error::Ownership)?;
            let m=file.metadata().map_err(|_|Error::Ownership)?;
            if !m.is_file() || m.dev()!=device || m.ino()!=inode || m.nlink()!=1
                || m.mode()&0o777!=0o600 || m.uid()!=unsafe{libc::geteuid()} {return Err(Error::Ownership);}
            Ok(Self{file,device,inode})
        }
        pub fn enter_at<'a,S:ImmutableStorage,F:FenceSource>(&self,path:&Path,storage:&'a mut S,source:&'a mut F)->Result<Transaction<'a,S,F>>{
            let guard=self.lock_at(path)?;
            Ok(Transaction{storage,source,_guard:HeldOwner::Owned(guard),poisoned:false})
        }
        // Separate open description, held across journal replay AND cached life.
        pub(super) fn lock_at(&self,path:&Path)->Result<Guard>{
            let another=Self::open_existing(path,self.device,self.inode)?;
            if unsafe{libc::flock(another.file.as_raw_fd(),libc::LOCK_EX|libc::LOCK_NB)}!=0{return Err(Error::Ownership);}
            let guard=Guard{file:Some(another.file)};
            let m=self.file.metadata().map_err(|_|Error::Ownership)?;
            if m.nlink()!=1{return Err(Error::Ownership);}
            Ok(guard)
        }
    }
}

#[cfg(test)]
mod tests;

#[allow(dead_code)]
mod apple;

#[allow(dead_code)]
mod issued_journal;

#[allow(dead_code)]
mod local_authority;
