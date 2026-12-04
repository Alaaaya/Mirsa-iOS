//! Bounded raw-response gate before ANY AFC construction.
//! This does not grant target identity or private filesystem authority.
use super::{Error,Result,SessionBinding};
use quick_xml::{Reader,events::Event};

pub trait Wire {
    /// MUST be read from the same pinned authenticated session, never a cache.
    fn current_binding(&mut self)->Result<SessionBinding>;
    fn send_exact_vend_container(&mut self)->Result<()>;
    fn read_exact(&mut self,size:usize)->Result<Vec<u8>>;
    /// Implementations MUST NOT construct AFC before this explicit final call.
    fn construct_afc(&mut self)->Result<()>;
}
fn compare(actual:&SessionBinding,expected:&SessionBinding)->Result<()>{
    if actual.live.is_empty()||actual.live!=actual.saved||actual!=expected {
        return Err(Error::Identity)
    } Ok(())
}
/// Intentionally supports ONLY strictly bounded XML reply grammar until a
/// separately reviewed binary-plist duplicate/trailing validator exists.
pub fn complete_xml(raw:&[u8])->Result<()>{
    if raw.is_empty()||raw.len()>4096||std::str::from_utf8(raw).is_err(){return Err(Error::Channel)}
    let mut r=Reader::from_reader(raw);r.config_mut().check_end_names=true;
    let mut step=0;let mut declaration=false;let mut doctype=false;
    loop{
        match r.read_event().map_err(|_|Error::Channel)?{
            Event::Decl(d)=>{
                if step!=0||declaration||doctype||d.version().map_err(|_|Error::Channel)?.as_ref()!=b"1.0"||
                    d.standalone().is_some(){return Err(Error::Channel)}
                if let Some(e)=d.encoding(){if e.map_err(|_|Error::Channel)?.as_ref()!=b"UTF-8"{return Err(Error::Channel)}}
                declaration=true;
            }
            Event::DocType(d)=>{
                let doctype_bytes: &[u8] = d.as_ref();
                if step!=0||doctype||doctype_bytes!=b"plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\""{
                    return Err(Error::Channel)
                }doctype=true;
            }
            Event::Start(e)=>{
                let name=e.name();let name=name.as_ref();
                let expected=match step{0=>b"plist".as_slice(),1=>b"dict",2=>b"key",5=>b"string",_=>return Err(Error::Channel)};
                if name!=expected{return Err(Error::Channel)}
                if step==0{
                    let a=e.attributes().collect::<std::result::Result<Vec<_>,_>>().map_err(|_|Error::Channel)?;
                    if a.len()!=1||a[0].key.as_ref()!=b"version"||a[0].value.as_ref()!=b"1.0"{return Err(Error::Channel)}
                }else if e.attributes().next().is_some(){return Err(Error::Channel)}
                step+=1;
            }
            Event::Text(t)=>{
                let value=t.decode().map_err(|_|Error::Channel)?;
                if step==3 {if value!="Status"{return Err(Error::Channel)}step=4;}
                else if step==6 {if value!="Complete"{return Err(Error::Channel)}step=7;}
                else if !value.bytes().all(|b|matches!(b,b' '|b'\r'|b'\n'|b'\t')){return Err(Error::Channel)}
            }
            Event::End(e)=>{
                let name=e.name();let name=name.as_ref();
                let expected=match step{4=>b"key".as_slice(),7=>b"string",8=>b"dict",9=>b"plist",_=>return Err(Error::Channel)};
                if name!=expected{return Err(Error::Channel)}step+=1;
            }
            Event::Eof=>return if step==10{Ok(())}else{Err(Error::Channel)},
            _=>return Err(Error::Channel)
        }
    }
}
pub fn vend_before_afc<W:Wire>(wire:&mut W,expected:&SessionBinding)->Result<()> {
    compare(&wire.current_binding()?,expected)?;
    wire.send_exact_vend_container()?;
    let header=wire.read_exact(4)?;
    let length=u32::from_be_bytes(header.try_into().map_err(|_|Error::Channel)?) as usize;
    if length==0||length>4096{return Err(Error::Bound)}
    let raw=wire.read_exact(length)?;
    if raw.len()!=length{return Err(Error::Channel)}
    complete_xml(&raw)?;
    compare(&wire.current_binding()?,expected)?;
    wire.construct_afc()
}
