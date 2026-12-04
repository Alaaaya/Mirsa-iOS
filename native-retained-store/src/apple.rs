//! Source adapter only. Not linked by Cargo or any Xcode build phase.
//! No public constructor until protected namespace/access-group authority exists.
use super::*;
use std::ffi::CString;
extern "C" {
    fn mirsa_retained_add(g:*const i8,k:*const i8,b:*const u8,n:usize)->i32;
    fn mirsa_retained_read(g:*const i8,k:*const i8,b:*mut *mut u8,n:*mut usize)->i32;
    fn mirsa_retained_delete(g:*const i8,k:*const i8)->i32;
    fn mirsa_retained_keys(g:*const i8,b:*mut *mut u8,n:*mut usize)->i32;
    fn mirsa_retained_free(b:*mut u8,n:usize);
}
pub(crate) struct AppleStorage {group:CString}
fn name(k:&str)->Result<CString>{
    if let Some(record)=k.strip_prefix("issued.") {
        RecordKey::parse(record)?;
    } else if RecordKey::parse(k).is_err() {
        let (kind,id)=k.split_once('.').ok_or(Error::Invalid)?;
        let n=id.parse::<u64>().map_err(|_|Error::Invalid)?;
        if !["reserve","complete","revoke"].contains(&kind)||n==0||n.to_string()!=id{return Err(Error::Invalid);}
    }
    CString::new(k).map_err(|_|Error::Invalid)
}
impl AppleStorage {
    fn copy(&self,key:Option<&str>)->Result<Option<Vec<u8>>>{
        let mut ptr=std::ptr::null_mut();let mut len=0;
        let key=key.map(name).transpose()?;
        let status=unsafe{match key {
            Some(ref k)=>mirsa_retained_read(self.group.as_ptr(),k.as_ptr(),&mut ptr,&mut len),
            None=>mirsa_retained_keys(self.group.as_ptr(),&mut ptr,&mut len),
        }};
        if status==-25300{return Ok(None);}
        if status!=0||len>262144||(len>0&&ptr.is_null()){
            if !ptr.is_null(){unsafe{mirsa_retained_free(ptr,len);}}
            return Err(Error::Storage);
        }
        let value=if len==0{vec![]}else{unsafe{std::slice::from_raw_parts(ptr,len)}.to_vec()};
        if !ptr.is_null(){unsafe{mirsa_retained_free(ptr,len);}}
        Ok(Some(value))
    }
}
impl ImmutableStorage for AppleStorage {
    fn read(&mut self,k:&str)->Result<Option<Vec<u8>>>{self.copy(Some(k))}
    fn add(&mut self,k:&str,v:&[u8])->Result<()>{
        let k=name(k)?;if v.len()>262144{return Err(Error::Invalid);}
        let s=unsafe{mirsa_retained_add(self.group.as_ptr(),k.as_ptr(),v.as_ptr(),v.len())};
        match s{0=>Ok(()),-25299=>Err(Error::Conflict),_=>Err(Error::Storage)}
    }
    fn delete(&mut self,k:&str)->Result<()>{
        let k=name(k)?;let s=unsafe{mirsa_retained_delete(self.group.as_ptr(),k.as_ptr())};
        match s{0|-25300=>Ok(()),_=>Err(Error::Storage)}
    }
    fn keys(&mut self)->Result<Vec<String>>{
        let raw=self.copy(None)?.unwrap_or_default();
        if raw.is_empty(){return Ok(vec![]);}
        if raw.last()!=Some(&0){return Err(Error::Invalid);}
        let mut keys=Vec::new();
        for part in raw[..raw.len()-1].split(|b|*b==0){
            let s=std::str::from_utf8(part).map_err(|_|Error::Invalid)?;name(s)?;
            if keys.iter().any(|k|k==s){return Err(Error::Conflict);} keys.push(s.to_string());
        }
        Ok(keys)
    }
}
