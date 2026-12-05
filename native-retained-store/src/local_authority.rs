//! Concrete disconnected local authority. Never constructed by the app.
//! Trusted provisioning pins a private directory, root and accepted-fence inode;
//! missing/unlinked authority is NEVER replaced. Not arbitrary-rollback defense.
use super::*;
use std::fs::{File,OpenOptions};
use std::io::{Read,Write};
use std::os::unix::{fs::{MetadataExt,OpenOptionsExt},io::{AsRawFd,FromRawFd}};
use std::path::{Path,PathBuf};
#[derive(Clone,Copy)] struct Pin {dev:u64,ino:u64}
impl Pin {
    fn of(f:&File)->Result<Self>{let m=f.metadata().map_err(|_|Error::Storage)?;Ok(Self{dev:m.dev(),ino:m.ino()})}
    fn matches(&self,m:&std::fs::Metadata)->bool{m.dev()==self.dev&&m.ino()==self.ino}
}
struct LocalAuthority {
    path:PathBuf, directory:Pin, root_pin:Pin, fence_pin:Pin, owner:Pin,
    key:VerifyingKey, context:Context, floor:u64,
    #[cfg(test)] fail_tombstone:u8,
}
impl LocalAuthority {
    // No public/production constructor. Inputs must come from independently
    // trusted same-app provisioning, NOT producer records or a user-chosen URL.
    fn open_existing(path:&Path,directory:Pin,root_pin:Pin,fence_pin:Pin,
        root:Hash,context:Context,floor:u64,guard:&ownership::Guard)->Result<Self>{
        let owner=Pin::of(guard.file.as_ref().ok_or(Error::Ownership)?)?;
        let result=Self{path:path.into(),directory,root_pin,fence_pin,owner,
            key:VerifyingKey::from_bytes(&root).map_err(|_|Error::Untrusted)?,context,floor,
            #[cfg(test)] fail_tombstone:0,
        };
        result.checked_root()?;
        Ok(result)
    }
    fn directory(&self)->Result<File>{
        let f=OpenOptions::new().read(true).custom_flags(libc::O_DIRECTORY|libc::O_NOFOLLOW|libc::O_CLOEXEC)
            .open(&self.path).map_err(|_|Error::Ownership)?;
        let m=f.metadata().map_err(|_|Error::Storage)?;
        if !self.directory.matches(&m)||!m.is_dir()||m.mode()&0o7777!=0o700
            ||m.uid()!=unsafe{libc::geteuid()}||m.nlink()<2{return Err(Error::Ownership);}
        Ok(f)
    }
    fn leaf(dir:&File,name:&str,create:bool)->Result<Option<File>>{
        let name=std::ffi::CString::new(name).map_err(|_|Error::Invalid)?;
        let flags=if create{libc::O_WRONLY|libc::O_CREAT|libc::O_EXCL}else{libc::O_RDONLY};
        let fd=unsafe{libc::openat(dir.as_raw_fd(),name.as_ptr(),flags|libc::O_NOFOLLOW|libc::O_CLOEXEC,0o600)};
        if fd<0 {
            let e=std::io::Error::last_os_error();
            if !create&&e.raw_os_error()==Some(libc::ENOENT){return Ok(None);}
            return Err(Error::Storage);
        }
        let file=unsafe{File::from_raw_fd(fd)};
        let m=file.metadata().map_err(|_|Error::Storage)?;
        if !m.is_file()||m.nlink()!=1||m.mode()&0o7777!=0o600
            ||m.uid()!=unsafe{libc::geteuid()}{return Err(Error::Ownership);}
        Ok(Some(file))
    }
    fn bytes(mut f:File,cap:usize)->Result<Vec<u8>>{
        let mut out=Vec::new();(&mut f).take((cap+1) as u64).read_to_end(&mut out).map_err(|_|Error::Storage)?;
        if out.len()>cap{return Err(Error::Invalid);}Ok(out)
    }
    fn checked_root(&self)->Result<File>{
        let dir=self.directory()?;
        let root=Self::leaf(&dir,"root",false)?.ok_or(Error::Untrusted)?;
        if !self.root_pin.matches(&root.metadata().map_err(|_|Error::Storage)?)
            ||Self::bytes(root,32)?!=self.key.as_bytes(){return Err(Error::Untrusted);}
        Ok(dir)
    }
    fn tombstone(&self,scope:&Revocation)->Result<(String,Vec<u8>)>{
        let (name,g)=match scope {
            Revocation::Relationship=>("revoke.t".into(),0),
            Revocation::Generation(g) if *g>0=>(format!("revoke.g.{g}"),*g),
            _=>return Err(Error::Invalid),
        };
        Ok((name,frame(b"MirsaNativeRefresh/local-revoke/v1",&[
            &self.context.relationship,&self.context.identity,&self.context.policy,&g.to_be_bytes()])))
    }
    fn absent(&self,dir:&File,scope:&Revocation)->Result<()>{
        let (name,expected)=self.tombstone(scope)?;
        if let Some(file)=Self::leaf(dir,&name,false)? {
            // Even malformed/partial evidence is NOT absence or permission.
            if Self::bytes(file,512)?!=expected{return Err(Error::Untrusted);}
            return Err(Error::Revoked);
        }
        Ok(())
    }
    fn checked_live(&self,g:Option<u64>)->Result<File>{
        let dir=self.checked_root()?;
        self.absent(&dir,&Revocation::Relationship)?;
        if let Some(g)=g {self.absent(&dir,&Revocation::Generation(g))?;}
        Ok(dir)
    }
    fn read_fence(&self)->Result<Fence>{
        let dir=self.checked_live(None)?;
        self.read_accepted(&dir)
    }
    fn read_accepted(&self,dir:&File)->Result<Fence>{
        let file=Self::leaf(&dir,"accepted",false)?.ok_or(Error::Untrusted)?;
        if !self.fence_pin.matches(&file.metadata().map_err(|_|Error::Storage)?){return Err(Error::Untrusted);}
        let data=Self::bytes(file,8256)?;
        let f=decode_fence(&data)?;
        verify(&self.key,&f.canonical()?,&f.signed)?;
        if f.context!=self.context {return Err(Error::Untrusted);}
        if f.epoch<self.floor{return Err(Error::Rollback);}
        Ok(f)
    }
}
impl FenceSource for LocalAuthority {
    fn current(&mut self)->Result<Fence>{self.read_fence()}
    fn root(&self)->VerifyingKey{self.key}
    fn minimum_epoch(&self)->u64{self.floor}
    fn owner_matches(&self,guard:&ownership::Guard)->Result<()>{
        let file=guard.file.as_ref().ok_or(Error::Ownership)?;
        let m=file.metadata().map_err(|_|Error::Ownership)?;
        if !self.owner.matches(&m)||m.nlink()!=1 {return Err(Error::Ownership);}Ok(())
    }
    fn live(&mut self,g:u64,_fingerprint:Hash)->Result<()>{self.checked_live(Some(g)).map(|_|())}
    fn writable(&mut self,g:u64)->Result<()>{
        let dir=self.checked_live(Some(g))?;self.read_accepted(&dir).map(|_|())
    }
    fn revoke(&mut self,scope:&Revocation)->Result<()>{
        let dir=self.checked_root()?;
        self.read_accepted(&dir)?;
        let (name,payload)=self.tombstone(scope)?;
        match self.absent(&dir,scope){
            Err(Error::Revoked)=>{
                // Retry may only re-sync/re-read an existing EXACT tombstone.
                let f=Self::leaf(&dir,&name,false)?.ok_or(Error::Untrusted)?;
                f.sync_all().map_err(|_|Error::Storage)?;
            },
            Ok(())=>{
                #[cfg(test)] if self.fail_tombstone==1{return Err(Error::Storage);}
                let mut f=Self::leaf(&dir,&name,true)?.ok_or(Error::Storage)?;
                f.write_all(&payload).map_err(|_|Error::Storage)?;
                f.sync_all().map_err(|_|Error::Storage)?;
            },
            Err(e)=>return Err(e),
        }
        dir.sync_all().map_err(|_|Error::Storage)?;
        #[cfg(test)] if self.fail_tombstone==2{return Err(Error::Storage);}
        let readback=Self::leaf(&dir,&name,false)?.ok_or(Error::Untrusted)?;
        if Self::bytes(readback,512)?!=payload{return Err(Error::Untrusted);}
        Ok(())
    }
}
// Strict bounded inverse of the existing canonical fence, plus detached sig.
// This is a local accepted-state file, NOT a producer-wire change.
fn decode_fence(data:&[u8])->Result<Fence>{
    if data.len()<64||data.len()>8256{return Err(Error::Invalid);}
    let split=data.len()-64;
    let mut rest=&data[..split];
    let mut fields=Vec::new();
    while !rest.is_empty(){
        if rest.len()<8{return Err(Error::Invalid);}
        let n=u64::from_be_bytes(rest[..8].try_into().map_err(|_|Error::Invalid)?);
        rest=&rest[8..];
        if n>rest.len() as u64{return Err(Error::Invalid);}
        let (p,r)=rest.split_at(n as usize);fields.push(p);rest=r;
        if fields.len()>13{return Err(Error::Invalid);}
    }
    if fields.len()!=13||fields[0]!=b"MirsaNativeRefresh/retained/v1/fence"
        ||fields[6].len()%32!=0{return Err(Error::Invalid);}
    fn h(b:&[u8])->Result<Hash>{b.try_into().map_err(|_|Error::Invalid)}
    fn n(b:&[u8])->Result<u64>{Ok(u64::from_be_bytes(b.try_into().map_err(|_|Error::Invalid)?))}
    let f=Fence{epoch:n(fields[1])?,generation:n(fields[2])?,commit:h(fields[3])?,anchor:h(fields[4])?,
        revoke_through:n(fields[5])?,revoked_fingerprints:fields[6].chunks_exact(32).map(h).collect::<Result<_>>()?,
        context:Context{relationship:h(fields[7])?,identity:h(fields[8])?,policy:h(fields[9])?},
        established_generation:n(fields[10])?,established_commit:h(fields[11])?,established_anchor:h(fields[12])?,
        signed:Signed{bytes:data[..split].to_vec(),signature:data[split..].try_into().map_err(|_|Error::Invalid)?}};
    if f.canonical()?.as_slice()!=&data[..split]{return Err(Error::Invalid);}Ok(f)
}
#[cfg(test)] mod tests;
