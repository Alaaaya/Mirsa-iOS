//! Explicit replacement contract for disposable signing copies only.
use super::*;
use serde::{Serialize,Deserialize};
use sha2::{Digest,Sha256};
#[derive(Clone,Serialize,Deserialize)]
#[serde(rename_all="camelCase",deny_unknown_fields)]
pub(super) struct Replacement {
 pub owner:String,pub load_path:String,pub bundled_path:String,
 pub original_sha256:String,pub source_sha256:String,
}
fn digest(p:&Path)->Result<String>{
 let mut f=File::open(p).map_err(err)?;let mut h=Sha256::new();let mut b=[0;65536];
 loop{let n=f.read(&mut b).map_err(err)?;if n==0{break}h.update(&b[..n]);}
 Ok(hex::encode(h.finalize()))
}
fn allowed(s:&str)->Result<()>{
 let p=relative(s)?;if p.to_str()!=Some(s)||s.split('/').any(|c|c.is_empty()||c=="."||c==".."){return Err("replacement_noncanonical_path".into())}
 let parts:Vec<_>=s.split('/').collect();
 let root=parts.len()==2&&parts[0]=="Frameworks";
 let extension=parts.len()==4&&parts[0]=="PlugIns"&&parts[1].ends_with(".appex")&&parts[2]=="Frameworks";
 if !root&&!extension{return Err("replacement_requires_standalone_frameworks_dylib".into())}
 let n=parts.last().ok_or("replacement_noncanonical_path")?.to_lowercase();
 if !n.ends_with(".dylib")||n.starts_with("libswift")||["mirsa","substrate","substitute","libhooker"].iter().any(|r|n.contains(r)){return Err("replacement_reserved_or_unsupported".into())}Ok(())
}
fn thin(path:&Path)->Result<Mach>{
 let d=read_macho(path)?;
 if d.len()<32||u32at(&d,0)?!=0xfeedfacf||u32at(&d,4)?!=0x0100000c||u32at(&d,8)?!=0{return Err("replacement_requires_thin_generic_arm64".into())}
 macho(d,true)
}
fn metadata(m:&Mach)->Result<Vec<Vec<u8>>>{
 let mut out=Vec::new();let mut ids=0;
 for command in &m.commands{
  let c=&command.data;let k=command.kind;
  if k==0xd{ids+=1;let off=u32at(c,8)? as usize;if c.len()<24||off<24||off>=c.len()||!c[off..].contains(&0){return Err("replacement_invalid_install_name".into())}}
  if matches!(k,0xc|0xd|0x18|0x80000018|0x1f|0x8000001f|0x20|0x23|0x80000023|0x8000001c|0x24|0x25|0x2f|0x30|0x32){out.push(c.clone());}
 }if ids!=1{return Err("replacement_requires_one_install_name".into())}Ok(out)
}
pub(super) fn validate(app:&Path,source:&Path,r:&Replacement)->Result<PathBuf>{
 tweak_targets::checked_ipa_tree(app)?;tweak_targets::checked_tree(source)?;
 if !fs::symlink_metadata(source).map_err(err)?.is_file(){return Err("replacement_source_not_regular_file".into())}
 allowed(&r.bundled_path)?;relative(&r.owner)?;
 if source.file_name()!=Path::new(&r.bundled_path).file_name(){return Err("replacement_requires_matching_filename".into())}
 let graph=existing_libraries::graph(app)?;
 if !graph.iter().any(|e|e.owner==r.owner&&e.load_path==r.load_path&&e.bundled_path.as_deref()==Some(&r.bundled_path)){return Err("replacement_stale_or_missing_exact_edge".into())}
 let name=Path::new(&r.bundled_path).file_name().ok_or("replacement_noncanonical_path")?;
 if graph.iter().any(|e|e.bundled_path.is_none()&&Path::new(&e.load_path).file_name()==Some(name)){return Err("replacement_ambiguous_incoming_dependency".into())}
 if graph.iter().any(|e|e.owner==r.bundled_path&&e.bundled_path.is_none()){return Err("replacement_unresolved_dependency".into())}
 let target=app.join(&r.bundled_path);
 if digest(&target)?!=r.original_sha256||digest(source)?!=r.source_sha256{return Err("replacement_stale_fingerprint".into())}
 let old=thin(&target)?;let new=thin(source)?;
 if metadata(&old)?!=metadata(&new)?{return Err("replacement_incompatible_loader_metadata".into())}
 Ok(PathBuf::from(&r.bundled_path))
}
pub(super) fn candidates(app:&Path,source:&Path,out:&Path)->Result<()>{
 tweak_targets::checked_tree(source)?;thin(source)?;
 let mut result=Vec::new();let source_sha256=digest(source)?;
 for edge in existing_libraries::graph(app)?{
  let Some(path)=edge.bundled_path else{continue};
  if allowed(&path).is_err()||source.file_name()!=Path::new(&path).file_name(){continue}
  let r=Replacement{owner:edge.owner,load_path:edge.load_path,bundled_path:path.clone(),original_sha256:digest(&app.join(path))?,source_sha256:source_sha256.clone()};
  if validate(app,source,&r).is_ok(){result.push(r)}
 }
 fs::write(out,serde_json::to_vec(&result).map_err(err)?).map_err(err)
}
pub(super) fn apply(app:&Path,source:&Path,r:&Replacement)->Result<()>{
 let destination=validate(app,source,r)?;
 fs::copy(source,app.join(destination)).map_err(err)?;Ok(())
}
#[cfg(test)]
mod tests{
 use super::*;
 fn binary(kind:u32,id:&str,dep:Option<&str>)->Vec<u8>{
  fn command(k:u32,s:&str)->Vec<u8>{let n=(24+s.len()+1+7)&!7;let mut c=vec![0;n];c[..4].copy_from_slice(&k.to_le_bytes());c[4..8].copy_from_slice(&(n as u32).to_le_bytes());c[8..12].copy_from_slice(&24u32.to_le_bytes());c[24..24+s.len()].copy_from_slice(s.as_bytes());c}
  let mut segment=vec![0;152];for(o,v)in [(0,0x19u32),(4,152),(64,1),(120,1024)]{put32(&mut segment,o,v);}segment[48..56].copy_from_slice(&4096u64.to_le_bytes());segment[112..120].copy_from_slice(&16u64.to_le_bytes());let mut cmds=vec![segment];if kind==6{cmds.push(command(0xd,id));}if let Some(d)=dep{cmds.push(command(0xc,d));}
  let mut b=vec![0;4096];for(a,v)in [(0,0xfeedfacfu32),(4,0x0100000c),(12,kind),(16,cmds.len()as u32),(20,cmds.iter().map(Vec::len).sum::<usize>()as u32)]{b[a..a+4].copy_from_slice(&v.to_le_bytes());}
  let mut at=32;for c in cmds{b[at..at+c.len()].copy_from_slice(&c);at+=c.len();}b
 }
 fn setup()->(tempfile::TempDir,PathBuf,PathBuf,Replacement){
  let t=tempfile::tempdir().unwrap();let app=t.path().join("Test.app");fs::create_dir_all(app.join("Frameworks")).unwrap();
  let mut p=plist::Dictionary::new();p.insert("CFBundleExecutable".into(),plist::Value::String("Main".into()));plist::Value::Dictionary(p).to_file_xml(app.join("Info.plist")).unwrap();
  fs::write(app.join("Main"),binary(2,"",Some("@loader_path/Frameworks/Original.dylib"))).unwrap();
  let original=app.join("Frameworks/Original.dylib");let data=binary(6,"@rpath/Original.dylib",None);fs::write(&original,&data).unwrap();
  let src=t.path().join("Original.dylib");let mut changed=data;changed[4000]=7;fs::write(&src,changed).unwrap();
  let r=Replacement{owner:"Main".into(),load_path:"@loader_path/Frameworks/Original.dylib".into(),bundled_path:"Frameworks/Original.dylib".into(),original_sha256:digest(&original).unwrap(),source_sha256:digest(&src).unwrap()};
  (t,app,src,r)
 }
 #[test]fn replacement_preserves_edges(){let(_t,a,s,r)=setup();let before=fs::read(a.join("Main")).unwrap();apply(&a,&s,&r).unwrap();assert_eq!(before,fs::read(a.join("Main")).unwrap());assert_eq!(fs::read(a.join(&r.bundled_path)).unwrap(),fs::read(s).unwrap());}
 #[test]fn stale_source_and_original_fail(){let(_t,a,s,mut r)=setup();r.source_sha256="bad".into();assert!(validate(&a,&s,&r).is_err());r.source_sha256=digest(&s).unwrap();r.original_sha256="bad".into();assert!(validate(&a,&s,&r).is_err());}
 #[test]fn wrong_edge_and_traversal_fail(){let(_t,a,s,mut r)=setup();r.owner="Wrong".into();assert!(validate(&a,&s,&r).is_err());for p in ["../Original.dylib","Frameworks/../Original.dylib","Frameworks/./Original.dylib","Resources/Original.dylib","Frameworks/libswiftCore.dylib","Frameworks/Mirsa.dylib"]{assert!(allowed(p).is_err(),"{p}");}}
 #[test]fn wrong_kind_architecture_and_fat_fail(){for (at,v)in [(12,2u32),(4,0x01000007),(8,2),(0,0xcafebabe)]{let(_t,a,s,mut r)=setup();let mut d=fs::read(&s).unwrap();d[at..at+4].copy_from_slice(&v.to_le_bytes());fs::write(&s,d).unwrap();r.source_sha256=digest(&s).unwrap();assert!(validate(&a,&s,&r).is_err());}}
 #[test]fn changed_dependency_or_install_name_fail(){let(_t,a,s,mut r)=setup();fs::write(&s,binary(6,"@rpath/Other.dylib",None)).unwrap();r.source_sha256=digest(&s).unwrap();assert!(validate(&a,&s,&r).is_err());fs::write(&s,binary(6,"@rpath/Original.dylib",Some("/usr/lib/libSystem.B.dylib"))).unwrap();r.source_sha256=digest(&s).unwrap();assert!(validate(&a,&s,&r).is_err());}
 #[test]fn candidate_inventory_readonly_and_rename_rejected(){let(t,a,s,r)=setup();let b=fs::read(a.join(&r.bundled_path)).unwrap();let o=t.path().join("out.json");candidates(&a,&s,&o).unwrap();let rows:Vec<Replacement>=serde_json::from_slice(&fs::read(o).unwrap()).unwrap();assert_eq!(rows.len(),1);assert_eq!(b,fs::read(a.join(&r.bundled_path)).unwrap());let other=t.path().join("Other.dylib");fs::copy(s,&other).unwrap();assert!(validate(&a,&other,&r).is_err());}
 fn item(s:&Path,r:Replacement)->tweak_targets::Injection{tweak_targets::Injection{id:"replacement".into(),library:s.to_string_lossy().into(),target:r.owner.clone(),method:Some("direct".into()),targets:vec![],shared_target:None,replacement:Some(r)}}
 #[test]fn native_plan_applies_on_copy_and_leaves_import_unchanged(){
 let(_t,a,s,r)=setup();let source=fs::read(&s).unwrap();let mut copy=r.clone();copy.source_sha256="stale".into();
 let old=fs::read(a.join(&r.bundled_path)).unwrap();assert!(tweak_targets::inject_plan(&a,&[item(&s,copy)],&[],false,false).is_err());assert_eq!(old,fs::read(a.join(&r.bundled_path)).unwrap());
 tweak_targets::inject_plan(&a,&[item(&s,r.clone())],&[],false,false).unwrap();assert_eq!(source,fs::read(a.join(&r.bundled_path)).unwrap());assert_eq!(source,fs::read(s).unwrap());
 }
 #[test]fn duplicate_plan_rejected_and_no_implicit_collision_bypass(){
 let(_t,a,s,r)=setup();let original=fs::read(a.join(&r.bundled_path)).unwrap();let one=item(&s,r.clone());let mut two=one.clone();two.id="two".into();
 assert!(tweak_targets::inject_plan_in_place(&a,&[one.clone(),two],&[],false,false).is_err());assert_eq!(original,fs::read(a.join(&r.bundled_path)).unwrap());
 let mut ordinary=one;ordinary.replacement=None;assert!(tweak_targets::inject_plan_in_place(&a,&[ordinary],&[],false,false).is_err());assert_eq!(original,fs::read(a.join(&r.bundled_path)).unwrap());
 }
 #[test]fn unresolved_incoming_same_basename_rejected(){
 let(_t,a,s,r)=setup();fs::write(a.join("Other"),binary(2,"",Some("@rpath/Original.dylib"))).unwrap();assert!(validate(&a,&s,&r).is_err());
 }
 #[cfg(unix)]#[test]fn symlink_source_or_destination_fail(){use std::os::unix::fs::symlink;let(t,a,s,r)=setup();let dir=t.path().join("syms");fs::create_dir(&dir).unwrap();let link=dir.join("Original.dylib");symlink(&s,&link).unwrap();assert!(validate(&a,&link,&r).is_err());let dst=a.join(&r.bundled_path);fs::remove_file(&dst).unwrap();symlink(&s,&dst).unwrap();assert!(validate(&a,&s,&r).is_err());}
}
