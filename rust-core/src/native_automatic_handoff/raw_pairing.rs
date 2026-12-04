//! Original XML bytes inspected before any permissive pairing conversion.
use super::{Error,Result};
use base64::{engine::general_purpose::STANDARD,Engine};
use curve25519_dalek::edwards::CompressedEdwardsY;
use ed25519_dalek::SigningKey;
use quick_xml::{Reader,events::Event};
use std::collections::BTreeMap;
use zeroize::Zeroizing;

pub struct RawPairing {
    pub host_seed:Zeroizing<[u8;32]>, pub host_public:[u8;32],
    pub host_identifier:String, pub alt_irk:Zeroizing<[u8;16]>,
    pub peer_public:[u8;32], pub peer_identifier:String, pub peer_udid:String,
    pub peer_alt_irk:Option<Zeroizing<[u8;16]>>,
}
enum Scalar {Text(String),Data(Zeroizing<Vec<u8>>)}
fn fail<T>()->Result<T>{Err(Error::Payload)}
fn ascii_id(s:&str)->bool{
    !s.is_empty()&&s.len()<=128&&s.bytes().all(|b|b.is_ascii_alphanumeric()||b==b'-')
}
fn point(p:[u8;32])->Result<[u8;32]>{
    let q=CompressedEdwardsY(p).decompress().ok_or(Error::Payload)?;
    if q.compress().to_bytes()!=p||q.is_small_order()||!q.is_torsion_free(){return fail()}
    Ok(p)
}
pub fn validate(raw:&[u8], live_id:&str)->Result<RawPairing>{
    if raw.is_empty()||raw.len()>65536||std::str::from_utf8(raw).is_err(){return fail()}
    let mut reader=Reader::from_reader(raw);
    reader.config_mut().check_end_names=true;
    let mut stack:Vec<Vec<u8>>=vec![];
    let mut dict_seen=false;
    let mut root_seen=false;let mut root_done=false;let mut declaration=false;let mut doctype=false;
    let mut values=BTreeMap::new();let mut key:Option<String>=None;
    let mut content=Zeroizing::new(String::new());
    let allowed=["public_key","private_key","identifier","alt_irk","peer_public_key",
        "peer_identifier","peer_udid","peer_alt_irk","peer_name","peer_model"];
    loop{
        match reader.read_event().map_err(|_|Error::Payload)?{
            Event::Decl(d)=>{
                if declaration||root_seen||doctype||!stack.is_empty(){return fail()}
                if d.version().map_err(|_|Error::Payload)?.as_ref()!=b"1.0"{return fail()}
                if let Some(e)=d.encoding(){if e.map_err(|_|Error::Payload)?.as_ref()!=b"UTF-8"{return fail()}}
                if d.standalone().is_some(){return fail()} declaration=true;
            }
            Event::DocType(d)=>{
                let doctype_bytes: &[u8] = d.as_ref();
                if doctype||root_seen||!stack.is_empty()||
                    doctype_bytes!=b"plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\""{
                    return fail()
                } doctype=true;
            }
            Event::Start(e)=>{
                if root_done{return fail()}
                let name=e.name().as_ref().to_vec();
                match stack.len(){
                    0=>{
                        if root_seen||name!=b"plist"{return fail()}
                        let attrs=e.attributes().collect::<std::result::Result<Vec<_>,_>>().map_err(|_|Error::Payload)?;
                        if attrs.len()!=1||attrs[0].key.as_ref()!=b"version"||attrs[0].value.as_ref()!=b"1.0"{return fail()}
                        root_seen=true;
                    }
                    1=>{if dict_seen||name!=b"dict"||e.attributes().next().is_some(){return fail()}dict_seen=true;},
                    2=>{
                        if e.attributes().next().is_some(){return fail()}
                        if key.is_none(){if name!=b"key"{return fail()}}
                        else if name!=b"string"&&name!=b"data"{return fail()}
                        content.clear();
                    }
                    _=>return fail()
                }
                stack.push(name);
            }
            Event::Text(t)=>{
                let text=t.decode().map_err(|_|Error::Payload)?;
                if stack.len()==3 {
                    if content.len().checked_add(text.len()).ok_or(Error::Bound)?>65536{return fail()}
                    content.push_str(&text);
                }else if !text.bytes().all(|b|matches!(b,b' '|b'\t'|b'\r'|b'\n')){return fail()}
            }
            Event::GeneralRef(r)=>{
                if stack.len()!=3||stack[2]==b"data"{return fail()}
                let encoded=format!("&{};",r.decode().map_err(|_|Error::Payload)?);
                let value=quick_xml::escape::unescape(&encoded).map_err(|_|Error::Payload)?;
                if content.len()+value.len()>65536{return fail()}content.push_str(&value);
            }
            Event::End(e)=>{
                let current=stack.pop().ok_or(Error::Payload)?;
                if current.as_slice()!=e.name().as_ref(){return fail()}
                match current.as_slice(){
                    b"key"=>{
                        if key.is_some()||!allowed.contains(&content.as_str())||values.contains_key(content.as_str()){return fail()}
                        key=Some(content.to_string());
                    }
                    b"string"=>{
                        let k=key.take().ok_or(Error::Payload)?;
                        values.insert(k,Scalar::Text(content.to_string()));
                    }
                    b"data"=>{
                        let k=key.take().ok_or(Error::Payload)?;
                        let clean:Zeroizing<String>=Zeroizing::new(content.chars()
                            .filter(|c|!matches!(c,' '|'\t'|'\r'|'\n')).collect());
                        let data=Zeroizing::new(STANDARD.decode(clean.as_bytes()).map_err(|_|Error::Payload)?);
                        if Zeroizing::new(STANDARD.encode(data.as_slice())).as_str()!=clean.as_str(){return fail()}
                        values.insert(k,Scalar::Data(data));
                    }
                    b"dict"=>if key.is_some(){return fail()},
                    b"plist"=>root_done=true,
                    _=>return fail(),
                }
            }
            Event::Eof=>break,
            // Empty nodes, CDATA, comments and PI are deliberately unsupported,
            // not silently normalized. Producer can emit only the frozen grammar.
            _=>return fail()
        }
    }
    if !root_seen||!root_done||!stack.is_empty()||key.is_some(){return fail()}
    let bytes=|k:&str,n:usize|->Result<&[u8]>{
        match values.get(k){Some(Scalar::Data(d))if d.len()==n=>Ok(d.as_slice()),_=>fail()}
    };
    let text=|k:&str|->Result<String>{
        match values.get(k){Some(Scalar::Text(s))if ascii_id(s)=>Ok(s.clone()),_=>fail()}
    };
    let seed:Zeroizing<[u8;32]>=Zeroizing::new(bytes("private_key",32)?.try_into().map_err(|_|Error::Payload)?);
    let public=point(bytes("public_key",32)?.try_into().map_err(|_|Error::Payload)?)?;
    if SigningKey::from_bytes(&seed).verifying_key().as_bytes()!=&public{return fail()}
    let peer=point(bytes("peer_public_key",32)?.try_into().map_err(|_|Error::Payload)?)?;
    if public==peer{return fail()}
    let host_identifier=text("identifier")?;let peer_identifier=text("peer_identifier")?;
    let peer_udid=text("peer_udid")?;
    if peer_udid!=live_id{return fail()}
    for k in ["peer_name","peer_model"]{
        if let Some(v)=values.get(k){
            match v {Scalar::Text(s)if s.len()<=256&&!s.chars().any(char::is_control)=>(),_=>return fail()}
        }
    }
    let peer_alt_irk=if values.contains_key("peer_alt_irk"){
        Some(Zeroizing::new(bytes("peer_alt_irk",16)?.try_into().map_err(|_|Error::Payload)?))
    }else{None};
    Ok(RawPairing{host_seed:seed,host_public:public,host_identifier,
        alt_irk:Zeroizing::new(bytes("alt_irk",16)?.try_into().map_err(|_|Error::Payload)?),
        peer_public:peer,peer_identifier,peer_udid,peer_alt_irk})
}
