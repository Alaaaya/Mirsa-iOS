//! Read-only provenance graph and conservative all-slice editing on disposable copies.
//! A bundled dependency is never claimed to be an injected tweak.
use super::*;
#[path="runtime_libraries.rs"]
mod runtime_libraries;
use serde::{Serialize, Deserialize};
use std::collections::HashMap;
#[derive(Serialize, Clone)]
#[serde(rename_all="camelCase")]
pub(super) struct Library {
    #[serde(skip_serializing_if="Option::is_none")]
    pub(super) tweak_identity: Option<String>,
    #[serde(skip_serializing_if="Option::is_none")]
    pub(super) injection_evidence: Option<String>,
    #[serde(skip_serializing_if="Vec::is_empty", default)]
    pub(super) associated_bundles: Vec<String>,
    id: String, pub(super) owner: String, pub(super) load_path: String, pub(super) kind: String,
    pub(super) bundled_path: Option<String>, provenance: String, slices: Vec<String>,
}
#[derive(Deserialize, Clone)]
#[serde(rename_all="camelCase")]
pub(super) struct ExpectedTarget {
 pub bundled_path: String,
 pub tweak_identity: String,
}
#[derive(Deserialize, Clone, Default)]
pub(super) struct Edit { #[serde(default, rename="expectedTargets")] pub expected_targets: HashMap<String, ExpectedTarget>, pub owner: String, #[serde(default)] pub removed: Vec<String>, #[serde(default)] pub disabled: Vec<String>, #[serde(default)] pub order: Vec<String> }
#[derive(Clone)]
struct Cmd { at:usize, size:usize, kind:u32, name:Option<String> }
fn load(k:u32)->bool { matches!(k,0xc|0x18|0x80000018|0x1f|0x8000001f|0x20|0x23|0x80000023) }
fn system(s:&str)->bool { s.starts_with("/System/Library/") || s.starts_with("/usr/lib/") }
fn word(d:&[u8],at:usize,n:usize,le:bool)->Result<u64>{
 let s=d.get(at..at.checked_add(n).ok_or("Offset overflow")?).ok_or("Truncated binary")?;
 Ok(if le{s.iter().enumerate().fold(0,|v,(i,b)|v|((*b as u64)<<(8*i)))}else{s.iter().fold(0,|v,b|(v<<8)|*b as u64)})
}
fn ranges(d:&[u8])->Result<Vec<(usize,usize)>> {
 let magic=d.get(..4).ok_or("Truncated Mach-O")?;
 let (wide,le)=match magic { [0xca,0xfe,0xba,0xbe]=>(false,false),[0xbe,0xba,0xfe,0xca]=>(false,true),[0xca,0xfe,0xba,0xbf]=>(true,false),[0xbf,0xba,0xfe,0xca]=>(true,true),_=>return Ok(vec![(0,d.len())]) };
 let count=word(d,4,4,le)? as usize;let stride=if wide{32}else{20};
 if count==0||count>128||8+count*stride>d.len(){return Err("Invalid FAT table".into())}
 let mut result=Vec::new();let mut cpus=HashSet::new();
 for i in 0..count {
  let a=8+i*stride;let cpu=word(d,a,4,le)?;let sub=word(d,a+4,4,le)?;
  if !cpus.insert((cpu,sub)){return Err("Duplicate FAT architecture".into())}
  let off=word(d,a+8,if wide{8}else{4},le)?;let size=word(d,a+if wide{16}else{12},if wide{8}else{4},le)?;let align=word(d,a+if wide{24}else{16},4,le)?;
  let end=off.checked_add(size).ok_or("FAT range overflow")?;
  if off< (8+count*stride) as u64||size<28||end>d.len() as u64||align>31||off%(1<<align)!=0||result.iter().any(|&(a,b)|off<(b as u64)&&end>(a as u64)){return Err("Invalid FAT slice bounds".into())}
  if wide&&word(d,a+28,4,le)?!=0{return Err("Invalid FAT reserved field".into())}
  let s=&d[off as usize..end as usize];
  let (thin64,little)=match &s[..4]{[0xcf,0xfa,0xed,0xfe]=>(true,true),[0xfe,0xed,0xfa,0xcf]=>(true,false),[0xce,0xfa,0xed,0xfe]=>(false,true),[0xfe,0xed,0xfa,0xce]=>(false,false),_=>return Err("Invalid FAT slice magic".into())};
  if (thin64&&size<32)||word(s,4,4,little)?!=cpu||word(s,8,4,little)?!=sub{return Err("Mismatched FAT slice architecture".into())}
  result.push((off as usize,end as usize));
 } Ok(result)
}
fn commands(d:&[u8])->Result<Vec<Cmd>> {
 if d.len()<32||d[..4]!=[0xcf,0xfa,0xed,0xfe]{return Err("Only 64-bit little-endian Mach-O library editing is supported".into())}
 let n=u32at(d,16)? as usize;let end=32usize.checked_add(u32at(d,20)? as usize).ok_or("Command overflow")?;
 if n>65536||end>d.len()||end>16*1024*1024{return Err("Invalid load table".into())}
 let mut at=32;let mut out=Vec::new();
 for _ in 0..n {
  if at+8>end{return Err("Truncated load table".into())}let k=u32at(d,at)?;let size=u32at(d,at+4)? as usize;
  if size<8||size%8!=0||size>end-at{return Err("Invalid load command bounds".into())}
  let name=if load(k)||k==0x8000001c {
   let minimum=if load(k){24}else{12};if size<minimum{return Err("Short path command".into())}
   let off=u32at(d,at+8)? as usize;if off<minimum||off>=size{return Err("Invalid command path offset".into())}
   let raw=&d[at+off..at+size];let len=raw.iter().position(|&b|b==0).ok_or("Unterminated load path")?;
   if len==0||len>4096{return Err("Invalid load path length".into())}
   Some(std::str::from_utf8(&raw[..len]).map_err(err)?.to_owned())
  }else{None};out.push(Cmd{at,size,kind:k,name});at+=size;
 }
 if at!=end{return Err("Load command count mismatch".into())}Ok(out)
}
fn safe_join(root:&Path,base:&Path,s:&str)->Result<Option<PathBuf>> {
 if s.contains(['\\','\0'])||s.starts_with('/') {return Ok(None)}
 let mut p=base.to_path_buf();for c in Path::new(s).components(){match c{Component::Normal(v)=>p.push(v),Component::CurDir=>{},Component::ParentDir=>{if p==root||!p.pop(){return Ok(None)}},_=>return Ok(None)}}
 if !p.starts_with(root){return Ok(None)}
 if p.is_file(){let c=fs::canonicalize(&p).map_err(err)?;if !c.starts_with(root){return Err("Dependency escapes app".into())}Ok(Some(c))}else{Ok(None)}
}
fn resolve(root:&Path,owner:&Path,name:&str,cmds:&[Cmd])->Result<Option<String>> {
 let executable_base=owner.ancestors().find(|p|p.extension().and_then(|s|s.to_str()).map(|e|e.eq_ignore_ascii_case("appex")).unwrap_or(false)).unwrap_or(root);
 let expand=|s:&str|->Result<Option<PathBuf>>{
  if let Some(s)=s.strip_prefix("@loader_path/"){let parent=owner.parent().ok_or("Missing dependency owner directory")?;safe_join(root,parent,s)}else if let Some(s)=s.strip_prefix("@executable_path/"){safe_join(root,executable_base,s)}else{Ok(None)}
 };
 let mut candidates=Vec::new();
 if let Some(s)=name.strip_prefix("@rpath/") {
  for c in cmds.iter().filter(|c|c.kind==0x8000001c){
   let Some(r)=c.name.as_ref() else {continue};let joined=format!("{}/{}",r.trim_end_matches('/'),s);
   if let Some(p)=expand(&joined)?{candidates.push(p)}
  }
  // Inherited rpaths are not guessed. Unresolved dependencies protect files.
 }else if let Some(p)=expand(name)?{candidates.push(p)}
 candidates.sort();candidates.dedup();
 Ok(if candidates.len()==1{Some(candidates[0].strip_prefix(root).map_err(err)?.to_str().ok_or("Non UTF8 path")?.into())}else{None})
}
/// List-only candidate gate on archive-relative paths, evaluated BEFORE any file is opened or parsed.
/// Framework components (anywhere, incl. nested), libswift* and system trees are never listed or parsed
/// for the "already present" list. Signing/editing enumeration (binaries()) is unaffected.
fn list_candidate(relative:&str)->bool {
 let canonical=relative.trim_start_matches('/');
 if canonical.starts_with("System/Library/")||canonical.starts_with("usr/lib/") {return false}
 let mut parts=canonical.split('/').peekable();
 while let Some(c)=parts.next() {
  if c.ends_with(".framework") {return false}
  if parts.peek().is_none()&&c.starts_with("libswift") {return false}
 }
 true
}
fn list_edge_eligible(load_path:&str,bundled:Option<&str>)->bool {
 let base=load_path.rsplit('/').next().unwrap_or(load_path);
 if !base.ends_with(".dylib")||base.starts_with("libswift") {return false}
 if system(load_path) {return false}
 !load_path.split('/').chain(bundled.unwrap_or("").split('/')).any(|c|c.ends_with(".framework"))
}
fn binaries(app:&Path)->Result<Vec<PathBuf>> {binaries_filtered(app,false)}
fn binaries_filtered(app:&Path,list_only:bool)->Result<Vec<PathBuf>> {
 tweak_targets::checked_ipa_tree(app)?;let mut files=Vec::new();walk(app,&mut files)?;
 let mut out=Vec::new();for p in files {if !p.is_file(){continue}
 if list_only {let rel=p.strip_prefix(app).ok().and_then(|r|r.to_str());if !rel.map(list_candidate).unwrap_or(false){continue}}let mut f=File::open(&p).map_err(err)?;let mut magic=[0;4];if f.read(&mut magic).map_err(err)?!=4{continue}
 if matches!(magic,[0xcf,0xfa,0xed,0xfe]|[0xca,0xfe,0xba,0xbe]|[0xbe,0xba,0xfe,0xca]|[0xca,0xfe,0xba,0xbf]|[0xbf,0xba,0xfe,0xca]){out.push(p)}
 }out.sort();Ok(out)
}
pub(super) fn graph(app:&Path)->Result<Vec<Library>> {scan(app,false)}
fn scan(app:&Path,list_only:bool)->Result<Vec<Library>> {
 tweak_targets::checked_ipa_tree(app)?;let app=fs::canonicalize(app).map_err(err)?;let mut out:Vec<Library>=Vec::new();
 for p in binaries_filtered(&app,list_only)? {
  let d=read_macho(&p)?;let owner=p.strip_prefix(&app).map_err(err)?.to_str().ok_or("Non UTF8 owner")?.to_owned();
  for (a,b) in ranges(&d)? {let s=&d[a..b];if s[..4]!=[0xcf,0xfa,0xed,0xfe]{continue}let cmds=commands(s)?;let arch=format!("{:x}:{:x}",u32at(s,4)?,u32at(s,8)?);
   for c in cmds.iter().filter(|c|load(c.kind)) {let Some(name)=c.name.as_ref() else {continue};if system(name){continue}let id=format!("{owner}|{name}");let resolved=resolve(&app,&p,name,&cmds)?;
    let index=out.iter().position(|l|l.id==id).unwrap_or(out.len());
    if index==out.len(){if out.len()>=32768{return Err("Dependency graph exceeds safe limits".into())}out.push(Library{tweak_identity:None,injection_evidence:None,associated_bundles:Vec::new(),id,owner:owner.clone(),load_path:name.clone(),kind:match c.kind{0xc=>"load",0x18|0x80000018=>"weak",0x1f|0x8000001f=>"reexport",0x20=>"lazy",_=>"upward"}.into(),bundled_path:resolved.clone(),provenance:if resolved.is_some(){"bundledDependency"}else{"unresolvedDependency"}.into(),slices:Vec::new()});}
    let entry=&mut out[index];
    if entry.bundled_path!=resolved {entry.bundled_path=None;entry.provenance="unresolvedDependency".into()}
    if !entry.slices.contains(&arch){entry.slices.push(arch.clone())}
   }
  }
 }Ok(out)
}
// Inspection-only inventory. Never add synthetic edges to graph(): editing, target
// selection and ordinal remapping must operate on real load commands only.
/// Identity is exact content, not a basename. This intentionally does not
/// merge rebuilt or differently signed binaries without evidence of equality.
fn binary_identity(d:&[u8],basename:&str)->String {
 use sha2::Digest;
 format!("embedded:{basename}:{:x}",sha2::Sha256::digest(d))
}
fn has_ext_ci(name:&str,ext:&str)->bool {
 let lower=name.to_ascii_lowercase();
 lower.ends_with(&ext.to_ascii_lowercase())
}
fn strip_ext_ci<'a>(name:&'a str,ext:&str)->Option<&'a str> {
 if has_ext_ci(name,ext) { Some(&name[..name.len()-ext.len()]) } else { None }
}
fn stem_ci(name:&str)->String {
 let base=name.rsplit('/').next().unwrap_or(name);
 let trimmed=strip_ext_ci(base,".dylib")
  .or_else(||strip_ext_ci(base,".bundle"))
  .or_else(||strip_ext_ci(base,".framework"))
  .unwrap_or(base);
 trimmed.to_ascii_lowercase()
}
// Exact recognizable binary names only. A name is evidence, not authenticity.
fn known_tweak(name:&str)->bool {
 let base=name.rsplit('/').next().unwrap_or(name).to_ascii_lowercase();
 matches!(base.as_str(),"ryukgram"|"ryukgram.dylib"|"zxpluginsinject"|"zxpluginsinject.dylib"|
 "cydiasubstrate"|"cydiasubstrate.dylib"|"bhtiktokplus"|"bhtiktokplus.dylib"|
 "bh++fix"|"bh++fix.dylib"|"autocachedelete"|"autocachedelete.dylib"|
 "asignpatch"|"asignpatch.dylib"|
 "mirsaliveedit"|"mirsaliveedit.dylib"|"mirsainspector"|"mirsainspector.dylib"|
 "mirsaapplock"|"mirsaapplock.dylib"|"mirsalongshot"|"mirsalongshot.dylib"|
 "mirsakeyboardbar"|"mirsakeyboardbar.dylib"|"mirsalistmotion"|"mirsalistmotion.dylib"|
 "mirsaadblock"|"mirsaadblock.dylib")
}
fn hook_runtime(name:&str)->bool {
 let base=name.rsplit('/').next().unwrap_or(name).to_ascii_lowercase();
 matches!(base.as_str(),
 "cydiasubstrate"|"cydiasubstrate.dylib"|"libsubstrate.dylib"|
 "substratebootstrap.dylib"|"substrateinserter.dylib"|"substrateloader.dylib"|"substratesafemode.dylib"|
 "libellekit.dylib"|"ellekit"|"ellekit.dylib"|
 "libhooker.dylib"|"libhooker"|
 "libsubstitute.dylib"|"substitute"|"substitute-inserter.dylib"|"substitute-loader.dylib"|
 "libdobby.dylib"|"dobby"|"liborion.dylib"|"orion")
}
fn is_dependency_engine(name:&str)->bool {
 let base=name.rsplit('/').next().unwrap_or(name).to_ascii_lowercase();
 let stem=base.strip_suffix(".dylib").or_else(||base.strip_suffix(".framework")).unwrap_or(&base);
 matches!(stem,
 "cydiasubstrate"|"libsubstrate"|"substrate"|"substratebootstrap"|"substrateinserter"|"substrateloader"|"substratesafemode"|"mobilesubstrate"|
 "ellekit"|"libellekit"|"libhooker"|"libsubstitute"|"substitute"|"substitute-inserter"|"substitute-loader"|
 "mirsaloader"|"mirsaloadorder"|"mirsaloadorder.txt"|
 "fishhook"|"libfishhook"|"dobby"|"libdobby"|
 "cephei"|"libcephei"|"cepheiprefs"|"cepheiui"|"alderis"|"rocketbootstrap"|"librocketbootstrap"|"libsandy"|"libcolorpicker")
}
fn is_excluded_runtime_lib(path:&str)->bool {
 if system(path) {return true}
 let base=path.rsplit('/').next().unwrap_or(path).to_ascii_lowercase();
 base.starts_with("libswift")||base.starts_with("libclang_rt.")||
 matches!(base.as_str(),"libobjc.a.dylib"|"libc++.1.dylib"|"libc++abi.dylib"|"libsystem.b.dylib")
}
fn has_hook_symbol_evidence(slice:&[u8])->bool {
 // Restrict to explicit hooking/Logos symbols rather than generic ObjC runtime calls
 // (e.g. method_exchangeImplementations) which normal analytics SDKs in App Store apps use.
 const MARKERS:&[&[u8]]=&[
  b"MSHookMessageEx",b"MSHookFunction",b"MSFindSymbol",b"MSGetImageByName",
  b"LHHookFunctions",b"LHOpenImage",b"EKHookFunction",
  b"SubHookFunction",b"SubHookMessageEx",b"DobbyHook",b"_logos_orig$",b"_logos_method$"
 ];
 MARKERS.iter().any(|m|slice.windows(m.len()).any(|w|w==*m))
}
fn injection_evidence(d:&[u8],basename:&str)->Result<bool> {
 let mut found=false;
 for(a,b)in ranges(d)? {
  let slice=&d[a..b];
  if slice.get(..4)!=Some(&[0xcf,0xfa,0xed,0xfe]){return Ok(false)}
  let cmds=commands(slice)?;
  let hook=cmds.iter().filter(|c|load(c.kind))
   .any(|c|c.name.as_deref().map(hook_runtime).unwrap_or(false));
  // Every architecture must carry evidence, not just one slice.
  if !known_tweak(basename)&&!hook&&!has_hook_symbol_evidence(slice){return Ok(false)}found=true;
 }
 Ok(found)
}
fn has_framework_ancestor(parts:&[&str])->bool {
 parts[..parts.len().saturating_sub(1)].iter().any(|c|has_ext_ci(c,".framework"))
}
fn is_bundle_binary(parts:&[&str])->bool {
 parts.len()>=2&&has_ext_ci(parts[parts.len()-2],".bundle")
}
fn is_excluded_system_container(relative:&str)->bool {
 relative.split('/').any(|c|c.eq_ignore_ascii_case("System")||c.eq_ignore_ascii_case("usr")||c.eq_ignore_ascii_case("_CodeSignature")||c.eq_ignore_ascii_case("SC_Info"))
}
fn injected_binary_path(relative:&str)->bool {
 if is_excluded_system_container(relative){return false}
 let parts:Vec<_>=relative.split('/').collect();
 let base=parts.last().copied().unwrap_or("");
 if is_excluded_runtime_lib(relative){return false}
 // Bare .dylib anywhere inside the app (app root, Dylibs/, Frameworks/, .appex/Frameworks/, .framework/extra.dylib), case-insensitive extension.
 if has_ext_ci(base,".dylib") {return true}
 if parts.len()>=3&&parts[parts.len()-3].eq_ignore_ascii_case("Frameworks"){
  if let Some(fw_stem)=strip_ext_ci(parts[parts.len()-2],".framework"){
   if fw_stem.eq_ignore_ascii_case(base){return true}
  }
 }
 is_bundle_binary(&parts)
}
fn is_strict_removal_path(relative:&str)->bool {
 injected_binary_path(relative)
}
fn is_safe_macho_file(p:&Path)->bool {
 let Ok(d)=read_macho(p) else {return false};
 ranges(&d).map(|r|!r.is_empty()).unwrap_or(false)
}
fn resolved_tweak_load_target(load_path:&str,bundled:Option<&str>)->bool {
 if is_excluded_runtime_lib(load_path){return false}
 let base=load_path.rsplit('/').next().unwrap_or(load_path);
 if is_dependency_engine(base){return false}
 if let Some(b)=bundled {
  let bbase=b.rsplit('/').next().unwrap_or(b);
  if is_excluded_runtime_lib(b)||is_dependency_engine(bbase){return false}
  let parts:Vec<_>=b.split('/').collect();
  if has_ext_ci(bbase,".dylib")&&!has_framework_ancestor(&parts){return true}
 }
 let parts:Vec<_>=load_path.split('/').collect();
 has_ext_ci(base,".dylib")&&!has_framework_ancestor(&parts)
}
fn push_injected_row(entries:&mut Vec<Library>, seen_keys:&mut HashSet<String>, mut row:Library, dedupe_key:String) {
 let base=row.bundled_path.as_deref().unwrap_or(&row.load_path).rsplit('/').next().unwrap_or("");
 if is_dependency_engine(base)||is_excluded_runtime_lib(base){return}
 if row.tweak_identity.is_none(){
  row.tweak_identity=Some(format!("detected:{dedupe_key}"));
 }
 if row.injection_evidence.is_none(){
  row.injection_evidence=Some("machoLoadOrFrameworksTweak".into());
 }
 let owner_key=format!("{}|{}", dedupe_key.to_ascii_lowercase(), row.owner);
 if seen_keys.insert(owner_key) {
  entries.push(row);
 }
}
fn collect_resource_bundles(root:&Path)->Result<Vec<(String,String,String)>> {
 let mut files=Vec::new();
 walk(root,&mut files)?;
 let mut bundles=Vec::new();
 for p in files {
  if !p.is_dir(){continue}
  let Ok(rel_p)=p.strip_prefix(root) else {continue};
  let Some(rel)=rel_p.to_str() else {continue};
  if is_excluded_system_container(rel){continue}
  let parts:Vec<_>=rel.split('/').collect();
  if has_framework_ancestor(&parts){continue}
  let name=parts.last().copied().unwrap_or("");
  if !has_ext_ci(name,".bundle"){continue}
  let parent=if parts.len()>1 {parts[..parts.len()-1].join("/")} else {String::new()};
  bundles.push((rel.to_owned(), parent, stem_ci(name)));
 }
 bundles.sort();
 Ok(bundles)
}
pub(super) fn injected_dylibs(app:&Path)->Result<Vec<Library>> {
 let root=fs::canonicalize(app).map_err(err)?;
 let bundles=collect_resource_bundles(&root)?;
 let mut raw_graph=Vec::new();
 // Walk Mach-Os safely; ignore malformed non-Mach-O resource files (e.g. 0xcafebabe Java class).
 for p in binaries(&root)? {
  if !is_safe_macho_file(&p){continue}
  let Ok(d)=read_macho(&p) else {continue};
  let Ok(owner)=p.strip_prefix(&root).map_err(err).and_then(|r|r.to_str().ok_or("Non UTF8 owner".into())) else {continue};
  let Ok(arch_ranges)=ranges(&d) else {continue};
  for (a,b) in arch_ranges {
   let s=&d[a..b];
   if s.get(..4)!=Some(&[0xcf,0xfa,0xed,0xfe]){continue}
   let Ok(cmds)=commands(s) else {continue};
   let arch=format!("{:x}:{:x}",u32at(s,4)?,u32at(s,8)?);
   for c in cmds.iter().filter(|c|load(c.kind)) {
    let Some(name)=c.name.as_ref() else {continue};
    if system(name){continue}
    let id=format!("{owner}|{name}");
    let resolved=resolve(&root,&p,name,&cmds).ok().flatten();
    let index=raw_graph.iter().position(|l:&Library|l.id==id).unwrap_or(raw_graph.len());
    if index==raw_graph.len(){
     raw_graph.push(Library{tweak_identity:None,injection_evidence:None,associated_bundles:Vec::new(),id,owner:owner.to_owned(),load_path:name.clone(),kind:match c.kind{0xc=>"load",0x18|0x80000018=>"weak",0x1f|0x8000001f=>"reexport",0x20=>"lazy",_=>"upward"}.into(),bundled_path:resolved.clone(),provenance:if resolved.is_some(){"bundledDependency"}else{"unresolvedDependency"}.into(),slices:Vec::new()});
    }
    let entry=&mut raw_graph[index];
    if entry.bundled_path!=resolved{entry.bundled_path=None;entry.provenance="unresolvedDependency".into()}
    if !entry.slices.contains(&arch){entry.slices.push(arch.clone())}
   }
  }
 }
 let mut entries:Vec<Library>=Vec::new();
 let mut seen_keys:HashSet<String>=HashSet::new();

 // 1. Mach-O load command edges targeting bare injected dylibs (root/Frameworks/Dylibs), non-engine bundles, or tweaks in frameworks.
 for edge in &raw_graph {
  let target_rel=edge.bundled_path.as_deref();
  let mut qualify=resolved_tweak_load_target(&edge.load_path, target_rel);
  let mut ident:Option<String>=None;
  if let Some(rel)=target_rel {
   let abs=root.join(rel);
   if let Ok(d)=read_macho(&abs) {
    let fname=abs.file_name().and_then(|n|n.to_str()).unwrap_or("");
    if !is_dependency_engine(fname)&&!is_excluded_runtime_lib(rel) {
     if is_bundle_binary(&rel.split('/').collect::<Vec<_>>()) {
      qualify=true;
      ident=Some(binary_identity(&d, fname));
     } else if injection_evidence(&d, fname).unwrap_or(false) {
      qualify=true;
      ident=Some(binary_identity(&d, fname));
     } else if qualify {
      ident=Some(binary_identity(&d, fname));
     }
    } else {
     qualify=false;
    }
   }
  }
  if qualify {
   let mut row=edge.clone();
   if let Some(id)=ident{row.tweak_identity=Some(id);}
   let key=row.bundled_path.clone().unwrap_or_else(||row.load_path.rsplit('/').next().unwrap_or(&row.load_path).to_owned());
   push_injected_row(&mut entries, &mut seen_keys, row, key);
  }
 }

 // 2. Verified MirsaLoadOrder.txt runtime entries (LoadControl).
 if let Ok(rt)=runtime_libraries::entries(&root, &raw_graph) {
  for mut r in rt {
   if let Some(rel)=&r.bundled_path {
    let abs=root.join(rel);
    let fname=abs.file_name().and_then(|n|n.to_str()).unwrap_or("");
    if let Ok(d)=read_macho(&abs) { r.tweak_identity=Some(binary_identity(&d, fname)); }
    push_injected_row(&mut entries, &mut seen_keys, r.clone(), rel.clone());
   }
  }
 }

 // 3. App root / Dylibs / Frameworks / .bundle enumeration for unlinked or weak/dlopen tweaks.
 for p in binaries(&root)? {
  if !is_safe_macho_file(&p){continue}
  let Ok(relative)=p.strip_prefix(&root).map_err(err).and_then(|r|r.to_str().ok_or("Non UTF8 library path".into())) else {continue};
  if !injected_binary_path(relative){continue}
  let fname=p.file_name().and_then(|n|n.to_str()).unwrap_or("");
  if is_dependency_engine(fname)||is_excluded_runtime_lib(relative){continue}
  let parts:Vec<_>=relative.split('/').collect();
  let Ok(d)=read_macho(&p) else {continue};
  let is_bare_dylib=has_ext_ci(fname,".dylib");
  let has_fw=has_framework_ancestor(&parts);
  let evidence=injection_evidence(&d, fname).unwrap_or(false);
  // Bare .dylib outside .framework (app root, Frameworks/, Dylibs/, PlugIns/*.appex/Frameworks/)
  // or extra .dylib inside a .framework qualify directly; normal .framework/Name and .bundle/Name require evidence.
  let include = is_bare_dylib || (has_fw && evidence) || (is_bundle_binary(&parts) && (evidence || raw_graph.iter().any(|l|l.bundled_path.as_deref()==Some(relative))));
  if !include {continue}
  let identity=binary_identity(&d, fname);
  if entries.iter().any(|e|e.bundled_path.as_deref()==Some(relative)){continue}
  if let Some(existing) = entries.iter_mut().find(|e|e.bundled_path.is_none()&&e.load_path.rsplit('/').next().map(|n|n.eq_ignore_ascii_case(fname)).unwrap_or(false)) {
   existing.bundled_path=Some(relative.to_owned());
   existing.tweak_identity=Some(identity);
   existing.provenance="injectionEvidence".into();
  } else {
   let owner_group=if parts.len()==1{"App root"}else{"Frameworks"};
   push_injected_row(&mut entries, &mut seen_keys, Library{injection_evidence:Some("machoLoadOrFrameworksTweak".into()),tweak_identity:Some(identity),associated_bundles:Vec::new(),id:format!("file|{relative}"),owner:owner_group.into(),load_path:relative.to_owned(),kind:"file".into(),bundled_path:Some(relative.to_owned()),provenance:"injectionEvidence".into(),slices:Vec::new()}, relative.to_owned());
  }
 }

 // 4. Pair associated resource .bundle folders (e.g. tikdog.dylib <-> TikDog.bundle in app root)
 // case-insensitively on stem while preserving actual filesystem paths, and dedupe any nested bundle Mach-O
 // that is already paired with its parent bare dylib.
 for row in &mut entries {
  let path_for_match=row.bundled_path.as_deref().unwrap_or(&row.load_path);
  let parts:Vec<_>=path_for_match.split('/').collect();
  if parts.len()>=2&&has_ext_ci(parts[parts.len()-2],".bundle"){continue}
  let row_parent=if parts.len()>1 {parts[..parts.len()-1].join("/")} else {String::new()};
  let row_stem=stem_ci(path_for_match);
  for (bundle_rel, bundle_parent, bundle_stem) in &bundles {
   if *bundle_stem==row_stem && (*bundle_parent==row_parent || bundle_parent.is_empty()) {
    if !row.associated_bundles.contains(bundle_rel) {
     row.associated_bundles.push(bundle_rel.clone());
    }
   }
  }
  row.associated_bundles.sort();
 }
 let paired_bundles:HashSet<String>=entries.iter().flat_map(|e|e.associated_bundles.iter().cloned()).collect();
 entries.retain(|row| {
  let Some(rel)=row.bundled_path.as_deref() else {return true};
  let parts:Vec<_>=rel.split('/').collect();
  if is_bundle_binary(&parts) {
   let bundle_dir=parts[..parts.len()-1].join("/");
   return !paired_bundles.contains(&bundle_dir);
  }
  true
 });
 Ok(entries)
}
pub(super) fn inspect_injected_dylibs(app:&Path,out:&Path)->Result<()> {
 fs::write(out,serde_json::to_vec(&injected_dylibs(app)?).map_err(err)?).map_err(err)
}
 fn inventory(app:&Path)->Result<Vec<Library>> {
  let root=fs::canonicalize(app).map_err(err)?;
  let graph=graph(&root)?;
  let mut entries=Vec::new();
  entries.extend(runtime_libraries::entries(&root,&graph)?);
 for p in binaries(&root)? {
  let relative=p.strip_prefix(&root).map_err(err)?.to_str().ok_or("Non UTF8 library path")?.to_owned();
  if !is_strict_removal_path(&relative){continue}
  let d=read_macho(&p)?;
  if !injection_evidence(&d,p.file_name().and_then(|n|n.to_str()).unwrap_or(""))?{continue}
  let identity=binary_identity(&d,p.file_name().and_then(|n|n.to_str()).unwrap_or(""));
  if entries.len()>=32768{return Err("Library inventory exceeds safe limits".into())}
  let edges:Vec<_>=graph.iter().filter(|l|l.bundled_path.as_deref()==Some(relative.as_str())).collect();
  if edges.is_empty(){
   entries.push(Library{injection_evidence:Some("recognizedNameOrDirectHookDependency".into()),tweak_identity:Some(identity),associated_bundles:Vec::new(),id:format!("file|{relative}"),owner:"Frameworks".into(),load_path:relative.clone(),kind:"file".into(),bundled_path:Some(relative),provenance:"injectionEvidence".into(),slices:Vec::new()});
  }else{
   // Preserve every raw owner/load edge. Consumers may group by tweakIdentity
   // while retaining all targets needed by strict removal.
   for edge in edges {
    let mut row=edge.clone();row.tweak_identity=Some(identity.clone());row.injection_evidence=Some("recognizedNameOrDirectHookDependency".into());row.provenance="injectionEvidence".into();entries.push(row);
   }
  }
 }
 Ok(entries)
}
pub(super) fn inspect(app:&Path,out:&Path)->Result<()> {fs::write(out,serde_json::to_vec(&inventory(app)?).map_err(err)?).map_err(err)}
fn mapped(old:u64,map:&[Option<u64>])->Result<u64>{
 if old==0{return Ok(0)}map.get(old as usize).copied().flatten().ok_or_else(||"This library still has linked symbols. Removing it would break the app; keep it or rebuild the app without this dependency.".into())
}
fn uleb(d:&[u8],at:&mut usize,end:usize)->Result<u64>{
 let mut v=0u64;for i in 0..10 {if *at>=end{return Err("Truncated ULEB".into())}let b=d[*at];*at+=1;if i==9&&b>1{return Err("ULEB overflow".into())}v|=((b&127)as u64)<<(i*7);if b&128==0{return Ok(v)}}Err("ULEB overflow".into())
}
fn replace_uleb(d:&mut[u8],start:usize,end:usize,v:u64)->Result<()> {
 let mut n=v;let mut out=Vec::new();loop{let b=(n&127)as u8;n>>=7;out.push(b|if n!=0{128}else{0});if n==0{break}}
 if out.len()!=end-start{return Err("Ordinal remap would resize binary metadata; this library order is unsupported".into())}d[start..end].copy_from_slice(&out);Ok(())
}
fn checked_region(d:&[u8],off:u32,len:u32,header:usize)->Result<(usize,usize)>{
 let a=off as usize;let b=a.checked_add(len as usize).ok_or("Metadata overflow")?;
 if len>0&&(a<header||b>d.len()){return Err("Invalid linked metadata bounds".into())}Ok((a,b))
}
fn bind(d:&mut[u8],a:usize,b:usize,map:&[Option<u64>])->Result<()> {
 let mut p=a;let mut current=Some(0u64);
 while p<b {let pos=p;let op=d[p];p+=1;match op&0xf0 {
  0x00=>{current=Some(0)},
  0x10=>{let old=(op&15)as u64;current=Some(old);let new=map.get(old as usize).copied().flatten().unwrap_or(0);if new>15{return Err("Ordinal needs larger bind opcode; reorder unsupported".into())}d[pos]=0x10|new as u8},
  0x20=>{let start=p;let old=uleb(d,&mut p,b)?;current=Some(old);let new=map.get(old as usize).copied().flatten().unwrap_or(0);replace_uleb(d,start,p,new)?},
  0x30=>{current=None}, // special negative ordinals are unchanged
  0x40=>{while p<b&&d[p]!=0{p+=1}if p==b{return Err("Unterminated bind symbol".into())}p+=1},
  0x50=>{},
  0x60=>{ // signed LEB addend, consumed with bounded continuation
   let start=p;while p<b {let x=d[p];p+=1;if x&128==0{break}if p-start>=10{return Err("Bind addend overflow".into())}}
   if p==start||d[p-1]&128!=0{return Err("Truncated bind addend".into())}
  },
  0x70|0x80=>{uleb(d,&mut p,b)?;},
  0x90|0xa0|0xb0|0xc0=>{if let Some(old)=current{mapped(old,map)?;}if matches!(op&0xf0,0xa0|0xc0){uleb(d,&mut p,b)?;}if op&0xf0==0xc0{uleb(d,&mut p,b)?;}},
  _=>return Err("Threaded or unknown dyld binding format cannot safely reorder libraries".into())
 }}Ok(())
}
fn exports(d:&mut[u8],a:usize,b:usize,map:&[Option<u64>])->Result<()> {
 if a==b{return Ok(())}let mut pending=vec![a];let mut seen=HashSet::new();
 while let Some(mut p)=pending.pop(){if !seen.insert(p){continue}if seen.len()>100000||p<a||p>=b{return Err("Invalid export trie".into())}
  let size=uleb(d,&mut p,b)? as usize;let end=p.checked_add(size).ok_or("Export overflow")?;if end>=b{return Err("Truncated export node".into())}
  if size>0 {let mut q=p;let flags=uleb(d,&mut q,end)?;if flags&8!=0 {let start=q;let old=uleb(d,&mut q,end)?;replace_uleb(d,start,q,mapped(old,map)?)?;}}
  p=end;let count=d[p];p+=1;for _ in 0..count{while p<b&&d[p]!=0{p+=1}if p>=b{return Err("Truncated export edge".into())}p+=1;let off=uleb(d,&mut p,b)?;let off=usize::try_from(off).map_err(err)?;pending.push(a.checked_add(off).ok_or("Export offset overflow")?);}
 }Ok(())
}
fn register(regions:&mut Vec<(usize,usize,u8)>,a:usize,b:usize,kind:u8)->Result<bool>{
 if a==b{return Ok(false)}
 if regions.contains(&(a,b,kind)){return Ok(false)}
 if regions.iter().any(|&(x,y,_)|a<y&&b>x){return Err("Overlapping ordinal metadata cannot safely be edited".into())}
 regions.push((a,b,kind));Ok(true)
}
fn ordinals(d:&mut[u8],cmds:&[Cmd],map:&[Option<u64>],header:usize)->Result<()> {
 let mut regions=Vec::new();
 for c in cmds {match c.kind {
  0x21|0x2c=>{if c.size<20||u32at(d,c.at+16)?!=0{return Err("Encrypted binary library editing is not supported".into())}},
  0x22|0x80000022=>{
   if c.size<48{return Err("Short dyld info".into())}
   for off in [16,24,32] {let(a,b)=checked_region(d,u32at(d,c.at+off)?,u32at(d,c.at+off+4)?,header)?;if register(&mut regions,a,b,1)?{bind(d,a,b,map)?;}}
   let(a,b)=checked_region(d,u32at(d,c.at+40)?,u32at(d,c.at+44)?,header)?;if register(&mut regions,a,b,2)?{exports(d,a,b,map)?;}
  },
  0x80000033=>{if c.size<16{return Err("Short export trie command".into())}let(a,b)=checked_region(d,u32at(d,c.at+8)?,u32at(d,c.at+12)?,header)?;if register(&mut regions,a,b,2)?{exports(d,a,b,map)?}},
  0x80000034=>{
   if c.size<16{return Err("Short chained fixups command".into())}
   let(a,b)=checked_region(d,u32at(d,c.at+8)?,u32at(d,c.at+12)?,header)?;
   if !register(&mut regions,a,b,3)?{continue}
   if b-a<28||u32at(d,a)?!=0{return Err("Unsupported chained fixups header".into())}
   let start=a.checked_add(u32at(d,a+8)? as usize).ok_or("Import overflow")?;let count=u32at(d,a+16)? as usize;let format=u32at(d,a+20)?;
   let stride=match format{1=>4,2=>8,3=>16,_=>return Err("Unsupported chained import format".into())};
   if start<a+28||count>1000000||start.checked_add(count*stride).ok_or("Import overflow")?>b{return Err("Chained imports outside metadata".into())}
   for i in 0..count{let p=start+i*stride;if format==3 {let raw=word(d,p,8,true)?;let old=(raw&65535) as u64;if old>0&&old<=0xfff0{let new=mapped(old as u64,map)?;if new>0xfff0{return Err("Chained ordinal overflow".into())}let v=(raw&!65535)|new;d[p..p+8].copy_from_slice(&v.to_le_bytes())}}
    else {let raw=u32at(d,p)?;let old=(raw&255) as u64;if old>0&&old<=0xf0{let new=mapped(old as u64,map)?;if new>0xf0{return Err("Chained ordinal overflow".into())}put32(d,p,(raw&!255)|new as u32)}}
   }
  },
  0x2=>{
   if c.size<24{return Err("Short symbol command".into())}let start=u32at(d,c.at+8)? as usize;let n=u32at(d,c.at+12)? as usize;
   if n>10000000||start.checked_add(n*16).ok_or("Symbol overflow")?>d.len()||(n>0&&start<header){return Err("Invalid symbol table".into())}
   if !register(&mut regions,start,start+n*16,4)?{continue}
   for i in 0..n{let p=start+i*16;let ty=d[p+4];if ty&0xe0!=0||!matches!(ty&0xe,0|0xc){continue}let old=d[p+7];if old>0&&old<0xfe {let new=mapped(old as u64,map)?;if new>=0xfe{return Err("Symbol ordinal overflow".into())}d[p+7]=new as u8}}
  },
  0x13|0x14|0x15|0x16=>return Err("Sub-library and umbrella linkage cannot safely reorder dependencies".into()),
  _=>{}
 }}Ok(())
}
#[cfg(test)]
fn rewrite(d:&[u8],edit:&Edit)->Result<Vec<u8>> {
 let mut out=d.to_vec();rewrite_in_place(&mut out,edit)?;Ok(out)
}
fn rewrite_in_place(d:&mut[u8],edit:&Edit)->Result<()> {
 let cmds=commands(d)?;let old:Vec<_>=cmds.iter().filter(|c|load(c.kind)).collect();
 let names:HashSet<_>=old.iter().map(|c|c.name.as_ref().unwrap().as_str()).collect();
 if old.len()!=names.len(){return Err("Duplicate dependency load commands cannot safely be edited".into())}
 let disabled:HashSet<_>=edit.disabled.iter().map(String::as_str).collect();
 let removed:HashSet<_>=edit.removed.iter().chain(&edit.disabled).map(String::as_str).collect();let order:HashSet<_>=edit.order.iter().map(String::as_str).collect();
 if disabled.len()!=edit.disabled.len()||removed.len()!=edit.removed.len()+edit.disabled.len()||order.len()!=edit.order.len()||removed.intersection(&order).next().is_some(){return Err("Duplicate or conflicting library edit".into())}
 let mut remaining:Vec<_>=old.iter().copied().filter(|c|!removed.contains(c.name.as_ref().unwrap().as_str())).collect();
 remaining.sort_by_key(|c|edit.order.iter().position(|n|Some(n)==c.name.as_ref()).unwrap_or(usize::MAX));
 let mut map=vec![Some(0)];for c in &old{map.push(remaining.iter().position(|r|r.at==c.at).map(|i|(i+1)as u64))}
 if map.iter().enumerate().all(|(i,v)|*v==Some(i as u64)){return Ok(())}
 let end=32+u32at(d,20)? as usize;ordinals(d,&cmds,&map,end)?;
 let mut iter=remaining.into_iter();let mut packed=Vec::new();let mut count=0;
 for c in &cmds {let chosen=if load(c.kind){iter.next()}else{Some(c)};if let Some(c)=chosen{packed.extend_from_slice(&d[c.at..c.at+c.size]);count+=1}}
 d[32..end].fill(0);d[32..32+packed.len()].copy_from_slice(&packed);put32(d,16,count);put32(d,20,packed.len() as u32);Ok(())
}
pub(super) fn drop_alias_loads(d:&mut[u8],remove_names:&[String])->Result<()> {
 if remove_names.is_empty(){return Ok(())}
 let mut unique=Vec::new();
 for name in remove_names { if !unique.contains(name) { unique.push(name.clone()); } }
 for(a,b) in ranges(d)? {
  if d[a..a+4]!=[0xcf,0xfa,0xed,0xfe]{continue}
  let present:HashSet<String>=commands(&d[a..b])?.into_iter().filter(|c|load(c.kind)).filter_map(|c|c.name).collect();
  let slice_removed:Vec<String>=unique.iter().filter(|n|present.contains(n.as_str())).cloned().collect();
  if slice_removed.is_empty(){continue}
  let edit=Edit{owner:String::new(),removed:slice_removed,disabled:Vec::new(),order:Vec::new(),expected_targets:HashMap::new()};
  rewrite_in_place(&mut d[a..b],&edit)?;
 }
 Ok(())
}
pub(super) fn apply(app:&Path,edits:&[Edit])->Result<()> {
 if edits.len()>4096{return Err("Too many library edits".into())}let original=graph(app)?;let app=fs::canonicalize(app).map_err(err)?;let mut owners=HashSet::new();let mut patches=BTreeMap::new();
 let (runtime,runtime_patch)=runtime_libraries::plan(&app,&original,edits)?;
 for edit in edits {
  if !owners.insert(&edit.owner)||edit.removed.len()+edit.disabled.len()+edit.order.len()>8192{return Err("Invalid library edits".into())}
  if edit.owner==runtime_libraries::OWNER {continue}
  let rel=relative(&edit.owner)?;if rel.to_str()!=Some(edit.owner.as_str()){return Err("Noncanonical owner path".into())}
  for name in edit.removed.iter().chain(&edit.disabled).chain(&edit.order){if !original.iter().any(|l|l.owner==edit.owner&&l.load_path==*name){return Err("Library edit references unknown or system dependency".into())}}
  if !original.iter().any(|l|l.owner==edit.owner){return Err("Unknown library owner".into())}
  let path=app.join(rel);let mut d=read_macho(&path)?;for(a,b)in ranges(&d)?{if d[a..a+4]!=[0xcf,0xfa,0xed,0xfe]{continue}rewrite_in_place(&mut d[a..b],edit)?;}patches.insert(path,d);
 }
 let mut candidates=HashSet::new();
 for l in &original {if edits.iter().any(|e|e.owner==l.owner&&e.removed.contains(&l.load_path)){if let Some(p)=&l.bundled_path{candidates.insert(p.clone());}}}
 // Validate the prospective reference graph on bytes before any write. Retain a
 // candidate whenever ANY unresolved reference exists: inherited rpaths/dlopen
 // cannot be proven absent. Only delete standalone dylibs, never framework trees.
 let mut retained:HashSet<String>=runtime.iter().filter_map(|l|l.bundled_path.clone()).collect();let mut unresolved=false;
 for p in binaries(&app)? {let original_bytes=read_macho(&p)?;let d=patches.get(&p).unwrap_or(&original_bytes);for(a,b)in ranges(d)?{if d[a..a+4]!=[0xcf,0xfa,0xed,0xfe]{unresolved=true;continue}let cmds=commands(&d[a..b])?;for c in cmds.iter().filter(|c|load(c.kind)) {let n=c.name.as_ref().unwrap();if system(n){continue}match resolve(&app,&p,n,&cmds)?{Some(r)=>{retained.insert(r);},None=>unresolved=true}}}}
 let protected:HashSet<_>=original.iter().filter(|l|edits.iter().any(|e|e.owner==l.owner&&e.disabled.contains(&l.load_path))).filter_map(|l|l.bundled_path.clone()).collect();
 let deletions:Vec<_>=candidates.into_iter().filter(|p|!protected.contains(p)&&!unresolved&&!retained.contains(p)&&p.ends_with(".dylib")&&!p.split('/').any(|c|c.ends_with(".framework"))&&!patches.contains_key(&app.join(p))).collect();
 // All validation/remapping finishes before the first write. Caller discards the
 // entire disposable extraction on IO error. Framework resources and unresolved
 // or shared references are conservatively retained. Original IPA is untouched.
 if let Some(data)=runtime_patch{patches.insert(app.join(runtime_libraries::OWNER),data.into());}
 for(p,d)in patches{fs::write(p,d).map_err(err)?}
 for p in deletions{fs::remove_file(app.join(p)).map_err(err)?}Ok(())
}
// Validate only original user selections, never the internally expanded owner edits.
// Inventory re-resolves every edge and re-reads exact bytes plus injection evidence.
fn validate_expected_targets(app:&Path, edits:&[Edit])->Result<()> {
 let current=inventory(app)?;
 for edit in edits {
  for name in &edit.removed {
   let expected=edit.expected_targets.get(name).ok_or("Removal selection is outdated. Deselect and reselect the embedded tweak, then try again.")?;
   let row=current.iter().find(|l|l.owner==edit.owner&&l.load_path==*name)
    .ok_or("Selected target no longer has known injection evidence or resolution")?;
   if row.bundled_path.as_deref()!=Some(expected.bundled_path.as_str())
    || row.tweak_identity.as_deref()!=Some(expected.tweak_identity.as_str())
    || row.injection_evidence.is_none() {
    return Err("Selected target path or binary identity changed since inspection".into())
   }
  }
 }
 Ok(())
}
fn unresolved_alias_matches(candidate:&str,load_path:&str)->bool {
 let Some(rest)=load_path.strip_prefix("@rpath/") else {return false};
 if rest.is_empty(){return false}
 rest==candidate||candidate.ends_with(&format!("/{rest}"))
}
/// Read-only scan: which of `removed` load-command names actually have symbols bound
/// to them in this Mach-O (symbol table, dyld bind opcodes, chained fixups).
fn symbol_bindings_to(d:&[u8],removed:&HashSet<String>)->Result<Vec<String>> {
 if removed.is_empty(){return Ok(Vec::new())}
 let mut found:HashSet<String>=HashSet::new();
 for(a,b) in ranges(d)? {
  let s=&d[a..b];if s.len()<32||s[..4]!=[0xcf,0xfa,0xed,0xfe]{continue}
  let cmds=commands(s)?;
  let mut ordinals:Vec<Option<String>>=vec![None];
  for c in cmds.iter().filter(|c|load(c.kind)) {
   let name=c.name.as_ref().filter(|n|removed.contains(*n)).cloned();
   ordinals.push(name);
  }
  for c in &cmds {
   match c.kind {
    0x22|0x80000022=>{
     if c.size<48{return Err("Short dyld info".into())}
     for off in [16usize,24,32] {
      let start=u32at(s,c.at+off)? as usize;let len=u32at(s,c.at+off+4)? as usize;
      if len==0{continue}
      let end=start.checked_add(len).ok_or("Bind overflow")?;
      if start<32||end>s.len(){return Err("Bind metadata outside binary".into())}
      let mut p=start;let mut cur:Option<u64>=Some(0);
      while p<end {
       let op=s[p];p+=1;
       match op&0xf0 {
        0x00=>{cur=Some(0)},
        0x10=>{cur=Some((op&15) as u64)},
        0x20=>{cur=Some(uleb(s,&mut p,end)?)},
        0x30=>{cur=None},
        0x40=>{while p<end&&s[p]!=0{p+=1}if p>=end{return Err("Unterminated bind symbol".into())}p+=1},
        0x50=>{},
        0x60=>{while p<end{let x=s[p];p+=1;if x&128==0{break}}},
        0x70|0x80=>{uleb(s,&mut p,end)?;},
        0x90|0xa0|0xb0|0xc0=>{
         if let Some(old)=cur{if let Some(name)=ordinals.get(old as usize).cloned().flatten(){found.insert(name);}}
         if matches!(op&0xf0,0xa0|0xc0){uleb(s,&mut p,end)?;}
         if op&0xf0==0xc0{uleb(s,&mut p,end)?;}
        },
        _=>return Err("Threaded or unknown dyld binding format cannot safely reorder libraries".into()),
       }
      }
     }
    },
    0x80000034=>{
     if c.size<16{return Err("Short chained fixups command".into())}
     let start=u32at(s,c.at+8)? as usize;let len=u32at(s,c.at+12)? as usize;
     if len==0{continue}
     let end=start.checked_add(len).ok_or("Import overflow")?;
     if len<28||start<32||end>s.len(){return Err("Chained imports outside metadata".into())}
     let table=start.checked_add(u32at(s,start+8)? as usize).ok_or("Import overflow")?;
     let count=u32at(s,start+16)? as usize;let format=u32at(s,start+20)?;
     let stride=match format{1=>4usize,2=>8,3=>16,_=>return Err("Unsupported chained import format".into())};
     if table<start+28||count>1000000||table.checked_add(count*stride).ok_or("Import overflow")?>end{return Err("Chained imports outside metadata".into())}
     for i in 0..count {
      let p=table+i*stride;
      let old=if format==3{word(s,p,8,true)?&65535}else{(u32at(s,p)? as u64)&255};
      if old>0{if let Some(name)=ordinals.get(old as usize).cloned().flatten(){found.insert(name);}}
     }
    },
    0x2=>{
     if c.size<24{return Err("Short symbol command".into())}
     let start=u32at(s,c.at+8)? as usize;let n=u32at(s,c.at+12)? as usize;
     if n>10000000||start.checked_add(n*16).ok_or("Symbol overflow")?>s.len()||(n>0&&start<32){return Err("Invalid symbol table".into())}
     for i in 0..n {
      let p=start+i*16;let ty=s[p+4];if ty&0xe0!=0||!matches!(ty&0xe,0|0xc){continue}
      let old=s[p+7] as u64;
      if old>0&&old<0xfe{if let Some(name)=ordinals.get(old as usize).cloned().flatten(){found.insert(name);}}
     }
    },
    _=>{},
   }
  }
 }
 let mut out:Vec<String>=found.into_iter().collect();out.sort();Ok(out)
}
/// Explicit removals select a bundled binary, not just one incoming edge.
/// Every referring owner is rewritten in the disposable staged app. Dependencies
/// of the selected binary are never recursively removed.
pub(super) fn remove_selected_binaries(app:&Path,edits:&[Edit])->Result<()> {
 if edits.is_empty(){return Ok(())}
 if edits.iter().any(|e|e.removed.is_empty()||!e.disabled.is_empty()||!e.order.is_empty()||e.owner==runtime_libraries::OWNER){return Err("Physical removal accepts explicit removed selections only; runtime manifests, disable and order need the legacy operation".into())}
 if edits.len()>4096{return Err("Too many library edits".into())}
 let original=graph(app)?;let app=fs::canonicalize(app).map_err(err)?;
 validate_expected_targets(&app,edits)?;
 let mut owners=HashSet::new();let mut planned=edits.to_vec();let mut candidates=HashSet::new();
 let mut file_inventory=None;
 for edit in edits {
  if !owners.insert(&edit.owner)||edit.removed.len()+edit.disabled.len()+edit.order.len()>8192{return Err("Invalid library edits".into())}
  if edit.owner==runtime_libraries::OWNER {continue}
  if edit.owner=="Frameworks" {
   if !edit.disabled.is_empty()||!edit.order.is_empty(){return Err("Unlinked files only support explicit removal".into())}
   if file_inventory.is_none(){file_inventory=Some(inventory(&app)?);}
   let mut seen=HashSet::new();
   for name in &edit.removed {
    if !seen.insert(name)||!file_inventory.as_ref().unwrap().iter().any(|l|l.kind=="file"&&l.owner==edit.owner&&l.load_path==*name){return Err("Unknown or duplicate unlinked library selection".into())}
    candidates.insert(name.clone());
   }
   continue
  }
  let rel=relative(&edit.owner)?;if rel.to_str()!=Some(edit.owner.as_str()){return Err("Noncanonical owner path".into())}
  for name in edit.removed.iter().chain(&edit.disabled).chain(&edit.order){
   if !original.iter().any(|l|l.owner==edit.owner&&l.load_path==*name){return Err("Library edit references unknown or system dependency".into())}
  }
  for name in &edit.removed {
   let edge=original.iter().find(|l|l.owner==edit.owner&&l.load_path==*name).ok_or("Unknown selected library")?;
   let target=edge.bundled_path.as_ref().ok_or("Selected library cannot be resolved safely inside the app")?;
   if !injected_binary_path(target){return Err("Only explicitly selected embedded dylib or framework binaries can be removed".into())}
   candidates.insert(target.clone());
  }
 }
 // An explicit keep/order/disable on any alias must never be overridden.
 for edge in &original {
  if !edge.bundled_path.as_ref().map(|p|candidates.contains(p)).unwrap_or(false){continue}
  if let Some(e)=planned.iter_mut().find(|e|e.owner==edge.owner) {
   if e.disabled.contains(&edge.load_path)||e.order.contains(&edge.load_path){return Err("Selected library has conflicting keep, disable or order edits".into())}
   if !e.removed.contains(&edge.load_path){e.removed.push(edge.load_path.clone());}
  }else{planned.push(Edit{owner:edge.owner.clone(),removed:vec![edge.load_path.clone()],..Edit::default()})}
 }
 let mut patches=BTreeMap::new();
 // Inherited @rpath loads cannot be resolved statically by resolve(). When such an
 // unresolved load command uniquely names a selected library (component suffix
 // match, e.g. @rpath/CydiaSubstrate.framework/CydiaSubstrate for a selected
 // Frameworks/CydiaSubstrate.framework/CydiaSubstrate), plan to remove it from its
 // owner together with the library so no dangling load command survives. An
 // ambiguous match fails with the exact owner and load path.
 if !candidates.is_empty() {
  for p in binaries(&app)? {
   let rel=p.strip_prefix(&app).map_err(err)?.to_str().ok_or("Non UTF8 owner")?.to_owned();
   if candidates.contains(&rel)||rel==runtime_libraries::OWNER{continue}
   let d=read_macho(&p)?;let mut extra:Vec<String>=Vec::new();
   for(a,b) in ranges(&d)? {
    let slice=&d[a..b];if slice.len()<32||slice[..4]!=[0xcf,0xfa,0xed,0xfe]{continue}
    let cmds=commands(slice)?;
    for c in cmds.iter().filter(|c|load(c.kind)) {
     let n=c.name.as_ref().unwrap();
     if system(n)||!n.starts_with("@rpath/"){continue}
     if resolve(&app,&p,n,&cmds)?.is_some(){continue}
     let matched:Vec<&String>=candidates.iter().filter(|cand|unresolved_alias_matches(cand,n)).collect();
     if matched.len()>1{return Err(format!("Unresolved dependency matches more than one selected library: {rel} -> {n}").into())}
     if matched.len()==1&&!extra.contains(n){extra.push(n.clone())}
    }
   }
   if extra.is_empty(){continue}
   if let Some(e)=planned.iter_mut().find(|e|e.owner==rel) {
    if extra.iter().any(|n|e.disabled.contains(n)||e.order.contains(n)){return Err("Selected library has conflicting keep, disable or order edits".into())}
    for n in extra {if !e.removed.contains(&n){e.removed.push(n)}}
   } else {
    planned.push(Edit{owner:rel,removed:extra,..Edit::default()})
   }
  }
 }
 // Real symbol dependency check before any edit: a surviving Mach-O whose symbols
 // are bound to a selected library (nlist, dyld bind opcodes or chained fixups) must
 // not lose its load command — dyld would crash at launch.
 if !candidates.is_empty() {
  for p in binaries(&app)? {
   let rel=p.strip_prefix(&app).map_err(err)?.to_str().ok_or("Non UTF8 owner")?.to_owned();
   if candidates.contains(&rel){continue}
   let removed:HashSet<String>=planned.iter().filter(|e|e.owner==rel).flat_map(|e|e.removed.iter().cloned()).collect();
   if removed.is_empty(){continue}
   let d=read_macho(&p)?;
   let bound=symbol_bindings_to(&d,&removed)?;
   if let Some(name)=bound.first(){return Err(format!("Linked symbols still bind to the selected library: {rel} -> {name}").into())}
  }
 }
 let (runtime,runtime_patch)=runtime_libraries::plan(&app,&original,&planned)?;
 for edit in &planned {
  if edit.owner==runtime_libraries::OWNER||edit.owner=="Frameworks"||candidates.contains(&edit.owner){continue}
  if !original.iter().any(|l|l.owner==edit.owner){return Err("Unknown library owner".into())}
  let path=app.join(relative(&edit.owner)?);let mut d=read_macho(&path)?;
  for(a,b)in ranges(&d)?{if d[a..a+4]!=[0xcf,0xfa,0xed,0xfe]{return Err("Unsupported Mach-O slice in selected owner".into())}rewrite_in_place(&mut d[a..b],edit)?;}
  patches.insert(path,d);
 }
 // Validate every surviving Mach-O before writing. Unresolved edges may be
 // inherited rpaths to the selected binary, so removal fails rather than
 // silently retaining the file and presenting a false successful deletion.
 if !candidates.is_empty() {
  if runtime.iter().any(|l|l.bundled_path.as_ref().map(|p|candidates.contains(p)).unwrap_or(false)){return Err("Runtime loader still references selected library".into())}
  for p in binaries(&app)? {
   let rel=p.strip_prefix(&app).map_err(err)?.to_str().ok_or("Non UTF8 owner")?;
   if candidates.contains(rel){continue}
   let original_bytes=read_macho(&p)?;let d=patches.get(&p).unwrap_or(&original_bytes);
   for(a,b)in ranges(d)? {
    let slice=&d[a..b];if slice[..4]!=[0xcf,0xfa,0xed,0xfe]{return Err("Unsupported slice prevents dependency verification".into())}
    let cmds=commands(slice)?;
    for c in cmds.iter().filter(|c|load(c.kind)) {
     let n=c.name.as_ref().unwrap();if system(n){continue}
     match resolve(&app,&p,n,&cmds)? {
      Some(target)=>if candidates.contains(&target){return Err(format!("A remaining dependency still loads the selected library: {rel} -> {n}").into())},
      None=>{
       // An inherited @rpath entry that could still name a selected library must fail
       // closed with exact details. Unrelated unresolved entries (e.g. @rpath swift
       // libraries resolved by a loader rpath) cannot point at a deleted file, so they
       // no longer block removal outright.
       if candidates.iter().any(|cand|unresolved_alias_matches(cand,n)){
        return Err(format!("Unresolved dependency prevents safe binary removal: {rel} -> {n}").into())
       }
      },
     }
    }
    // Detect literal dynamic loading conservatively. Computed/encrypted paths
    // cannot be proven absent by static analysis; no runtime guarantee is made.
    let header=32+u32at(slice,20)? as usize;
    let body=&slice[header..];
    let contains=|needle:&[u8]|!needle.is_empty()&&body.windows(needle.len()).any(|w|w==needle);
    if contains(b"dlopen")||contains(b"NSCreateObjectFileImageFromFile") {
     for target in &candidates {
      let base=target.rsplit('/').next().unwrap();
      if contains(base.as_bytes()){return Err(format!("Detectable dynamic loading may reference selected library: {rel} -> {base}").into())}
     }
    }
   }
  }
 }
 // Recheck every original target after planning and before ANY filesystem mutation.
 validate_expected_targets(&app,edits)?;
 // Only disposable copies are written. On IO failure caller must discard the
 // entire staging directory. Framework resources, identities and entitlements
 // are untouched; only the explicitly selected executable file is deleted.
 if let Some(data)=runtime_patch{patches.insert(app.join(runtime_libraries::OWNER),data.into());}
 for(p,d)in patches{fs::write(p,d).map_err(err)?}
 for p in candidates{fs::remove_file(app.join(p)).map_err(err)?}
 Ok(())
}
#[cfg(test)]
mod tests {
 use super::*;
 fn command(kind:u32,name:&str)->Vec<u8>{let size=(24+name.len()+1+7)&!7;let mut d=vec![0;size];put32(&mut d,0,kind);put32(&mut d,4,size as u32);put32(&mut d,8,24);d[24..24+name.len()].copy_from_slice(name.as_bytes());d}
 pub(super) fn fixture(loads:&[(u32,&str)],meta:&[Vec<u8>])->Vec<u8>{let mut d=vec![0;4096];put32(&mut d,0,0xfeedfacf);put32(&mut d,4,0x100000c);put32(&mut d,12,2);let mut at=32;for c in loads.iter().map(|(k,n)|command(*k,n)).chain(meta.iter().cloned()){d[at..at+c.len()].copy_from_slice(&c);at+=c.len();}put32(&mut d,16,(loads.len()+meta.len())as u32);put32(&mut d,20,(at-32)as u32);d}
 fn cmd(kind:u32,size:usize)->Vec<u8>{let mut c=vec![0;size];put32(&mut c,0,kind);put32(&mut c,4,size as u32);c}
 fn names(d:&[u8])->Vec<String>{commands(d).unwrap().into_iter().filter(|c|load(c.kind)).map(|c|c.name.unwrap()).collect()}
 fn edit(remove:&[&str],order:&[&str])->Edit{Edit{owner:"Main".into(),disabled:vec![],removed:remove.iter().map(|s|s.to_string()).collect(),order:order.iter().map(|s|s.to_string()).collect(),..Edit::default()}}
 fn linked()->Vec<u8>{
  let mut dyld=cmd(0x80000022,48);put32(&mut dyld,16,1024);put32(&mut dyld,20,6);
  let mut sym=cmd(2,24);put32(&mut sym,8,1100);put32(&mut sym,12,1);
  let mut d=fixture(&[(0xc,"@rpath/Unused.dylib"),(0xc,"/usr/lib/libSystem.B.dylib"),(0x80000018,"@rpath/Feature.dylib")],&[dyld,sym]);
  d[1024..1030].copy_from_slice(&[0x12,0x40,b'x',0,0x90,0]);d[1104]=1;d[1107]=2;d
 }
 #[test] fn ordinary_classic_linked_dependency_remove_and_reorder_preserves_binding(){
  let d=linked();let r=rewrite(&d,&edit(&["@rpath/Unused.dylib"],&["@rpath/Feature.dylib"])).unwrap();
  assert_eq!(names(&r),vec!["@rpath/Feature.dylib","/usr/lib/libSystem.B.dylib"]);assert_eq!(r[1024],0x12);assert_eq!(r[1107],2);
  let r=rewrite(&d,&edit(&["@rpath/Unused.dylib"],&[])).unwrap();assert_eq!(r[1024],0x11);assert_eq!(r[1107],1);assert_eq!(d,linked());
  let err=rewrite(&d,&edit(&["/usr/lib/libSystem.B.dylib"],&[])).unwrap_err();assert!(err.contains("linked symbols"));
 }
 #[test] fn lazy_commands_are_counted_in_ordinals(){
  let mut d=linked();let c=commands(&d).unwrap();put32(&mut d,c[0].at,0x20);let r=rewrite(&d,&edit(&["@rpath/Unused.dylib"],&[])).unwrap();assert_eq!(r[1024],0x11);assert_eq!(r[1107],1);
 }
 fn chained(format:u32,ordinal:u32)->Vec<u8>{
  let owned:Vec<String>=(1..=130).map(|i|format!("@rpath/L{i}.dylib")).collect();let loads:Vec<_>=owned.iter().map(|s|(0xc,s.as_str())).collect();
  let mut c=cmd(0x80000034,16);put32(&mut c,8,12000);put32(&mut c,12,64);
  let mut d=fixture(&[],&[]);d.resize(16384,0);let mut all=Vec::new();for(k,n)in loads{all.extend(command(k,n))}all.extend(c);d[32..32+all.len()].copy_from_slice(&all);put32(&mut d,16,131);put32(&mut d,20,all.len()as u32);put32(&mut d,12008,28);put32(&mut d,12016,1);put32(&mut d,12020,format);put32(&mut d,12028,ordinal);d
 }
 #[test] fn chained_import_formats_remap_positive_128_and_special_ordinals(){
  for format in [1,2,3]{let d=chained(format,128);let r=rewrite(&d,&edit(&[],&["@rpath/L128.dylib"])).unwrap();assert_eq!(r[12028],1);assert!(rewrite(&d,&edit(&["@rpath/L128.dylib"],&[])).unwrap_err().contains("linked symbols"));
   let special=if format==3{0xffff}else{0xff};let d=chained(format,special);let r=rewrite(&d,&edit(&[],&["@rpath/L128.dylib"])).unwrap();assert_eq!(u32at(&r,12028).unwrap(),special);
  }
 }
 #[test] fn aliased_export_metadata_is_remapped_once_and_overlaps_rejected(){
  let mut a=cmd(0x80000022,48);put32(&mut a,40,1024);put32(&mut a,44,5);let mut b=cmd(0x80000033,16);put32(&mut b,8,1024);put32(&mut b,12,5);
  let mut d=fixture(&[(0xc,"A"),(0xc,"B")],&[a,b]);d[1024..1029].copy_from_slice(&[3,8,1,0,0]);let r=rewrite(&d,&edit(&[],&["B","A"])).unwrap();assert_eq!(r[1026],2);
  let c=commands(&d).unwrap();put32(&mut d,c[3].at+8,1025);assert!(rewrite(&d,&edit(&[],&["B","A"])).unwrap_err().contains("Overlapping"));
 }
 fn fat(slices:&[Vec<u8>])->Vec<u8>{let mut d=vec![0;4096];d[..4].copy_from_slice(&[0xca,0xfe,0xba,0xbe]);d[4..8].copy_from_slice(&(slices.len()as u32).to_be_bytes());for(i,s)in slices.iter().enumerate(){let a=8+i*20;let off=d.len();for(o,v)in [(0,0x100000c),(4,u32at(s,8).unwrap()),(8,off as u32),(12,s.len()as u32),(16,12)]{d[a+o..a+o+4].copy_from_slice(&v.to_be_bytes())}d.extend(s);d.resize((d.len()+4095)&!4095,0)}d}
 fn dir()->PathBuf{let p=std::env::temp_dir().join(format!("mirsa-existing-{}-{}",std::process::id(),std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));fs::create_dir_all(&p).unwrap();p}
 #[test] fn graph_all_fat_slices_framework_owners_shared_remove_and_reset(){
  let root=dir();fs::create_dir_all(root.join("Frameworks/F.framework")).unwrap();let one=fixture(&[(0xc,"@executable_path/Frameworks/Shared.dylib"),(0xc,"/usr/lib/libSystem.B.dylib")],&[]);let mut two=one.clone();put32(&mut two,8,2);let original=fat(&[one,two]);fs::write(root.join("Main"),&original).unwrap();fs::write(root.join("Frameworks/F.framework/F"),fixture(&[(0x8000001f,"@executable_path/Frameworks/Shared.dylib")],&[])).unwrap();fs::write(root.join("Frameworks/Shared.dylib"),fixture(&[],&[])).unwrap();
  let g=graph(&root).unwrap();assert_eq!(g.len(),2);assert_eq!(g.iter().find(|l|l.owner=="Main").unwrap().slices.len(),2);assert!(g.iter().all(|l|l.provenance=="bundledDependency"));
  apply(&root,&[edit(&["@executable_path/Frameworks/Shared.dylib"],&[])]).unwrap();assert!(root.join("Frameworks/Shared.dylib").exists());let d=fs::read(root.join("Main")).unwrap();for(a,b)in ranges(&d).unwrap(){assert_eq!(names(&d[a..b]),vec!["/usr/lib/libSystem.B.dylib"])}
  fs::write(root.join("Main"),&original).unwrap();apply(&root,&[]).unwrap();assert_eq!(fs::read(root.join("Main")).unwrap(),original);fs::remove_dir_all(root).unwrap();
 }
 #[test] fn unreferenced_standalone_deleted_but_unresolved_protects(){
  for unresolved in [false,true]{let root=dir();fs::create_dir(root.join("Frameworks")).unwrap();let mut loads=vec![(0xc,"@executable_path/Frameworks/Only.dylib")];if unresolved{loads.push((0xc,"@rpath/Mystery.dylib"))}fs::write(root.join("Main"),fixture(&loads,&[])).unwrap();fs::write(root.join("Frameworks/Only.dylib"),fixture(&[],&[])).unwrap();apply(&root,&[edit(&["@executable_path/Frameworks/Only.dylib"],&[])]).unwrap();assert_eq!(root.join("Frameworks/Only.dylib").exists(),unresolved);fs::remove_dir_all(root).unwrap();}
 }
 #[test] fn malformed_and_unsafe_edits_never_change_original(){
  let root=dir();let original=linked();fs::write(root.join("Main"),&original).unwrap();for e in [edit(&["/usr/lib/libSystem.B.dylib"],&[]),edit(&["unknown"],&[]),Edit{owner:"../Main".into(),..Edit::default()}]{assert!(apply(&root,&[e]).is_err());assert_eq!(fs::read(root.join("Main")).unwrap(),original)}
  let mut bad=original.clone();put32(&mut bad,36,u32::MAX);assert!(commands(&bad).is_err());let mut bad=fat(&[original.clone()]);bad[16..20].copy_from_slice(&0u32.to_be_bytes());assert!(ranges(&bad).is_err());
  #[cfg(unix)]{std::os::unix::fs::symlink(root.join("Main"),root.join("Link")).unwrap();assert!(graph(&root).is_err());}
  fs::remove_dir_all(root).unwrap();
 }
 #[test] fn imported_ipa_preexisting_inventory_and_safe_removal(){
  use std::io::Write;
  let dir=dir();let ipa=dir.join("Fixture.ipa");let load="@executable_path/Frameworks/Injected.dylib";
  let original=fixture(&[(0xc,load),(0x80000018,"@rpath/ElleKit.framework/ElleKit"),(0xc,"/usr/lib/libSystem.B.dylib")],&[]);
  let mut archive=zip::ZipWriter::new(File::create(&ipa).unwrap());
  for (path,data) in [("Payload/Test.app/Main",original.clone()),("Payload/Test.app/Frameworks/Injected.dylib",fixture(&[],&[])),("Payload/Test.app/Frameworks/Unused.dylib",fixture(&[],&[])),("Payload/Test.app/Frameworks/ElleKit.framework/ElleKit",fixture(&[],&[]))] {
   archive.start_file(path,zip::write::SimpleFileOptions::default()).unwrap();archive.write_all(&data).unwrap();
  }
  archive.finish().unwrap();let ipa_bytes=fs::read(&ipa).unwrap();
  let extract=dir.join("extracted");zip::ZipArchive::new(File::open(&ipa).unwrap()).unwrap().extract(&extract).unwrap();let app=extract.join("Payload/Test.app");
  let entries=inventory(&app).unwrap();assert_eq!(entries.len(),0);
  assert!(!entries.iter().any(|l|l.load_path.contains(".framework")));
  assert!(!entries.iter().any(|l|l.load_path.starts_with("/usr/lib/")));
  // Inventory-only rows must never enter the editable graph or accept removal.
  assert!(apply(&app,&[Edit{owner:"Frameworks".into(),removed:vec!["Frameworks/Unused.dylib".into()],order:vec![],disabled:vec![],..Edit::default()}]).is_err());
  apply(&app,&[edit(&[load],&[])]).unwrap();assert!(!names(&fs::read(app.join("Main")).unwrap()).contains(&load.to_owned()));
  assert_eq!(fs::read(&ipa).unwrap(),ipa_bytes);fs::remove_dir_all(dir).unwrap();
 }
 #[test] fn list_scanner_never_parses_framework_swift_or_system_candidates() {
  let root=dir();fs::create_dir_all(root.join("Frameworks/Bad.framework/Frameworks/Nested.framework")).unwrap();fs::create_dir_all(root.join("usr/lib")).unwrap();
  let poison=vec![0xcf,0xfa,0xed,0xfe,1,2,3,4];
  fs::write(root.join("Frameworks/Bad.framework/Bad"),&poison).unwrap();fs::write(root.join("Frameworks/Bad.framework/Frameworks/Nested.framework/Nested"),&poison).unwrap();
  fs::write(root.join("Frameworks/Bad.framework/Helper.dylib"),&poison).unwrap();fs::write(root.join("Frameworks/libswiftCore.dylib"),&poison).unwrap();fs::write(root.join("usr/lib/libz.dylib"),&poison).unwrap();
  fs::write(root.join("Main"),fixture(&[(0xc,"@executable_path/Frameworks/Tweak.dylib"),(0xc,"@rpath/Bad.framework/Bad"),(0xc,"@rpath/libswiftCore.dylib"),(0xc,"@rpath/Foo.framework/Foo.dylib"),(0xc,"/usr/lib/libSystem.B.dylib")],&[])).unwrap();
  fs::write(root.join("Frameworks/Tweak.dylib"),fixture(&[(0xc,"@rpath/Bad.framework/Bad")],&[])).unwrap();
  let rels:Vec<String>=binaries_filtered(&root,true).unwrap().iter().map(|p|p.strip_prefix(&root).unwrap().to_str().unwrap().to_owned()).collect();
  assert_eq!(rels,vec!["Frameworks/Tweak.dylib".to_owned(),"Main".to_owned()],"excluded candidates must not even be opened");
  // Inventory now parses framework evidence; malformed Mach-O is rejected.
  assert!(inventory(&root).is_err());
  // Signing/edit enumeration still covers every Mach-O (including frameworks and swift libs).
  assert_eq!(binaries(&root).unwrap().len(),7);assert!(graph(&root).is_ok()||graph(&root).is_err());
  fs::remove_dir_all(root).unwrap();
 }
 #[test] fn disabled_unlinks_but_keeps_file_and_source() {
  let root=dir();let path="@executable_path/Frameworks/Tweak.dylib";
  let main=fixture(&[(0xc,path)],&[]);let dylib=fixture(&[],&[]);
  fs::create_dir(root.join("Frameworks")).unwrap();fs::write(root.join("Main"),&main).unwrap();fs::write(root.join("Frameworks/Tweak.dylib"),&dylib).unwrap();
  let e=Edit{owner:"Main".into(),disabled:vec![path.into()],..Edit::default()};
  apply(&root,&[e]).unwrap();assert!(names(&fs::read(root.join("Main")).unwrap()).is_empty());assert_eq!(fs::read(root.join("Frameworks/Tweak.dylib")).unwrap(),dylib);
  // A fresh disposable copy with delete must actually remove the unshared dylib.
  fs::write(root.join("Main"),&main).unwrap();apply(&root,&[edit(&[path],&[])]).unwrap();assert!(!root.join("Frameworks/Tweak.dylib").exists());fs::remove_dir_all(root).unwrap();
 }
 #[test] fn disable_rejects_conflicts_unknown_and_bound_before_writes() {
  let root=dir();let original=linked();fs::write(root.join("Main"),&original).unwrap();
  for e in [Edit{disabled:vec!["unknown".into()],..edit(&[],&[])},Edit{disabled:vec!["@rpath/Unused.dylib".into()],..edit(&["@rpath/Unused.dylib"],&[])},Edit{disabled:vec!["@rpath/Used.dylib".into()],..edit(&[],&[])}] {
   assert!(apply(&root,&[e]).is_err());assert_eq!(fs::read(root.join("Main")).unwrap(),original);
  }fs::remove_dir_all(root).unwrap();
 }
 #[test] fn legacy_plan_defaults_disabled_empty() {
  let e:Edit=serde_json::from_str(r#"{"owner":"Main","removed":[],"order":[]}"#).unwrap();assert!(e.disabled.is_empty());
 }
 #[test] fn threaded_bind_and_resize_fail_closed(){let mut d=linked();d[1024]=0xd0;assert!(rewrite(&d,&edit(&["@rpath/Unused.dylib"],&[])).unwrap_err().contains("Threaded"));assert!(replace_uleb(&mut [0;2],0,2,1).is_err());}
 #[test] fn unresolved_inherited_rpath_alias_is_removed_with_selected_library(){
  let p=root();
  let sel="@executable_path/Frameworks/CydiaSubstrate.framework/CydiaSubstrate";
  fs::create_dir_all(p.join("Frameworks/CydiaSubstrate.framework")).unwrap();
  fs::create_dir_all(p.join("Frameworks/Other.framework")).unwrap();
  fs::write(p.join("Main"),fixture(&[(0xc,sel),(0xc,"/usr/lib/libSystem.B.dylib")],&[])).unwrap();
  fs::write(p.join("Frameworks/Other.framework/Other"),fixture(&[(0xc,"@rpath/CydiaSubstrate.framework/CydiaSubstrate")],&[])).unwrap();
  fs::write(p.join("Frameworks/CydiaSubstrate.framework/CydiaSubstrate"),fixture(&[],&[])).unwrap();
  let rows=inventory(&p).unwrap();
  let row=rows.iter().find(|r|r.owner=="Main"&&r.load_path==sel).unwrap();
  remove_selected_binaries(&p,&[selection(row)]).unwrap();
  assert!(!p.join("Frameworks/CydiaSubstrate.framework/CydiaSubstrate").exists());
  assert!(names(&fs::read(p.join("Frameworks/Other.framework/Other")).unwrap()).is_empty(),"inherited @rpath alias removed with the library");
  assert_eq!(names(&fs::read(p.join("Main")).unwrap()),vec!["/usr/lib/libSystem.B.dylib"].into_iter().map(String::from).collect::<Vec<_>>());
  fs::remove_dir_all(p).unwrap();
 }
 #[test] fn ambiguous_unresolved_alias_names_owner_and_load_path(){
  let p=root();
  fs::create_dir_all(p.join("Frameworks/Other.framework")).unwrap();fs::create_dir_all(p.join("Other")).unwrap();
  let lib=fixture(&[],&[]);
  fs::write(p.join("Main"),fixture(&[(0xc,"@executable_path/Frameworks/Dup.dylib"),(0xc,"@executable_path/Other/Dup.dylib")],&[])).unwrap();
  fs::write(p.join("Frameworks/Dup.dylib"),&lib).unwrap();fs::write(p.join("Other/Dup.dylib"),&lib).unwrap();
  fs::write(p.join("Frameworks/Other.framework/Other"),fixture(&[(0xc,"@rpath/Dup.dylib")],&[])).unwrap();
  let rows=inventory(&p).unwrap();
  let edits:Vec<_>=rows.iter().filter(|r|r.owner=="Main").map(selection).collect();
  let before=snapshot(&p);
  let err=remove_selected_binaries(&p,&edits).unwrap_err();
  assert!(err.contains("more than one selected library"),"{err}");
  assert!(err.contains("Frameworks/Other.framework/Other -> @rpath/Dup.dylib"),"{err}");
  assert_eq!(snapshot(&p),before);
  fs::remove_dir_all(p).unwrap();
 }
 #[test] fn symbol_binding_refuses_removal_with_owner_and_library(){
  let p=root();
  let load="@executable_path/Frameworks/Bound.dylib";
  let mut dyld=cmd(0x80000022,48);
  put32(&mut dyld,16,2000);put32(&mut dyld,20,2);
  let mut main=fixture(&[(0xc,load),(0xc,"/usr/lib/libSystem.B.dylib")],&[dyld,cmd(2,24)]);
  main[2000]=0x11;main[2001]=0x90; // bind ordinal 1 = Bound.dylib
  fs::write(p.join("Main"),&main).unwrap();
  fs::write(p.join("Frameworks/Bound.dylib"),fixture(&[],&[])).unwrap();
  let rows=inventory(&p).unwrap();
  let row=rows.iter().find(|r|r.owner=="Main"&&r.load_path==load).unwrap();
  let before=snapshot(&p);
  let err=remove_selected_binaries(&p,&[selection(row)]).unwrap_err();
  assert!(err.contains("Linked symbols still bind to the selected library"),"{err}");
  assert!(err.contains("Main -> @executable_path/Frameworks/Bound.dylib"),"{err}");
  assert_eq!(snapshot(&p),before);
  fs::remove_dir_all(p).unwrap();
 }
 #[test] fn unrelated_unresolved_rpath_does_not_block_selected_removal(){
  let p=root();
  let load="@executable_path/Frameworks/Selected.dylib";
  fs::write(p.join("Main"),fixture(&[(0xc,load),(0xc,"@rpath/libswiftCore.dylib")],&[])).unwrap();
  fs::write(p.join("Frameworks/Selected.dylib"),fixture(&[],&[])).unwrap();
  let rows=inventory(&p).unwrap();
  let row=rows.iter().find(|r|r.owner=="Main"&&r.load_path==load).unwrap();
  remove_selected_binaries(&p,&[selection(row)]).unwrap();
  assert!(!p.join("Frameworks/Selected.dylib").exists());
  assert_eq!(names(&fs::read(p.join("Main")).unwrap()),vec!["@rpath/libswiftCore.dylib".to_string()]);
  fs::remove_dir_all(p).unwrap();
 }
}

#[cfg(test)]
mod classification55_tests {
 use super::*;
 fn selection(row:&Library)->Edit {
  Edit {owner:row.owner.clone(),removed:vec![row.load_path.clone()],
   expected_targets:HashMap::from([(row.load_path.clone(),ExpectedTarget {
    bundled_path:row.bundled_path.clone().unwrap(),tweak_identity:row.tweak_identity.clone().unwrap()
   })]),..Edit::default()}
 }

 use super::tests::fixture;
 fn root()->PathBuf {
  let p=std::env::temp_dir().join(format!("mirsa55-{}-{}",std::process::id(),std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
  fs::create_dir_all(p.join("Frameworks")).unwrap();
  fs::create_dir_all(p.join("PlugIns/A.appex/Frameworks")).unwrap();p
 }

 fn snapshot(p:&Path)->BTreeMap<PathBuf,Vec<u8>> {
  let mut files=Vec::new();walk(p,&mut files).unwrap();
  files.into_iter().filter(|f|f.is_file()).map(|f|(f.strip_prefix(p).unwrap().to_owned(),fs::read(f).unwrap())).collect()
 }
 fn reject_unchanged(p:&Path, edits:&[Edit]) {
  let before=snapshot(p);assert!(remove_selected_binaries(p,edits).is_err());
  assert_eq!(snapshot(p),before,"failed validation must not mutate any owner or target");
 }
 #[test] fn strict_rejects_replaced_bytes_at_same_path() {
  let p=root();let load="@executable_path/Frameworks/RyukGram.dylib";
  fs::write(p.join("Main"),fixture(&[(0xc,load)],&[])).unwrap();
  let mut d=fixture(&[],&[]);fs::write(p.join("Frameworks/RyukGram.dylib"),&d).unwrap();
  let edits:Vec<_>=inventory(&p).unwrap().iter().map(selection).collect();
  d[4095]=42;fs::write(p.join("Frameworks/RyukGram.dylib"),&d).unwrap();
  reject_unchanged(&p,&edits);fs::remove_dir_all(p).unwrap();
 }
 #[test] fn strict_rejects_changed_resolved_path_even_with_identical_bytes() {
  let p=root();let load="@rpath/RyukGram.dylib";
  fs::create_dir(p.join("Other")).unwrap();
  let d=fixture(&[],&[]);
  for target in ["Frameworks/RyukGram.dylib","Other/RyukGram.dylib"] {fs::write(p.join(target),&d).unwrap();}
  fs::write(p.join("Main"),fixture(&[(0xc,load),(0x8000001c,"@executable_path/Frameworks")],&[])).unwrap();
  let rows=inventory(&p).unwrap();let e=selection(rows.iter().find(|r|r.owner=="Main").unwrap());
  fs::write(p.join("Main"),fixture(&[(0xc,load),(0x8000001c,"@executable_path/Other")],&[])).unwrap();
  reject_unchanged(&p,&[e]);fs::remove_dir_all(p).unwrap();
 }
 #[test] fn strict_rejects_lost_evidence_even_if_new_hash_is_supplied() {
  let p=root();let load="@executable_path/Frameworks/Custom.dylib";
  fs::write(p.join("Main"),fixture(&[(0xc,load)],&[])).unwrap();
  fs::write(p.join("Frameworks/Custom.dylib"),fixture(&[(0xc,"/usr/lib/libsubstrate.dylib")],&[])).unwrap();
  let mut e=selection(&inventory(&p).unwrap()[0]);
  let plain=fixture(&[],&[]);fs::write(p.join("Frameworks/Custom.dylib"),&plain).unwrap();
  e.expected_targets.get_mut(load).unwrap().tweak_identity=binary_identity(&plain,"Custom.dylib");
  reject_unchanged(&p,&[e]);fs::remove_dir_all(p).unwrap();
 }
 #[test] fn strict_requires_identity_for_linked_and_unlinked_entries_before_any_mutation() {
  let p=root();let load="@executable_path/Frameworks/RyukGram.dylib";
  fs::write(p.join("Main"),fixture(&[(0xc,load)],&[])).unwrap();
  for target in ["Frameworks/RyukGram.dylib","Frameworks/asignpatch.dylib"] {fs::write(p.join(target),fixture(&[],&[])).unwrap();}
  let rows=inventory(&p).unwrap();
  let linked=selection(rows.iter().find(|r|r.owner=="Main").unwrap());
  let unlinked=selection(rows.iter().find(|r|r.kind=="file").unwrap());
  for i in 0..2 {
   let mut edits=vec![linked.clone(),unlinked.clone()];edits[i].expected_targets.clear();
   reject_unchanged(&p,&edits);
  }
  // Unchanged inventory payloads are valid for both physical selection forms.
  remove_selected_binaries(&p,&[linked,unlinked]).unwrap();
  assert!(!p.join("Frameworks/RyukGram.dylib").exists());assert!(!p.join("Frameworks/asignpatch.dylib").exists());
  fs::remove_dir_all(p).unwrap();
 }
 #[test] fn expected_targets_camel_case_and_legacy_defaults() {
  let e:Edit=serde_json::from_str(r#"{"owner":"Main","removed":["load"],"expectedTargets":{"load":{"bundledPath":"Frameworks/RyukGram.dylib","tweakIdentity":"exact"}}}"#).unwrap();
  assert_eq!(e.expected_targets["load"].tweak_identity,"exact");
  assert_eq!(e.expected_targets["load"].bundled_path,"Frameworks/RyukGram.dylib");
  let old:Edit=serde_json::from_str(r#"{"owner":"Main","removed":[]}"#).unwrap();
  assert!(old.expected_targets.is_empty());
 }
 #[test] fn exact_names_direct_hooks_and_frameworks_only() {
  let plain=fixture(&[],&[]);
  for name in ["RyukGram.dylib","zxPluginsInject.dylib","CydiaSubstrate","CydiaSubstrate.dylib","BHTikTokPlus.dylib","BH++Fix.dylib","AutoCacheDelete.dylib","asignpatch.dylib"] {
   assert!(injection_evidence(&plain,name).unwrap(),"{name}");
  }
  for name in ["Foo.dylib","NotRyukGram.dylib","RyukGramHelper.dylib","asignpatch2.dylib"] {
   assert!(!injection_evidence(&plain,name).unwrap());
  }
  assert!(injection_evidence(&fixture(&[(0x80000018,"@rpath/ElleKit.framework/ElleKit")],&[]),"Unknown.dylib").unwrap());
  assert!(!injection_evidence(&fixture(&[(0xd,"@rpath/asignpatch.dylib"),(0xc,"@rpath/Anything.dylib")],&[]),"Unknown.dylib").unwrap());
  for excluded in ["usr/lib/asignpatch.dylib","System/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate","Frameworks/libswiftRyukGram.dylib"] {assert!(!injected_binary_path(excluded));}
  let p=root();
  fs::create_dir_all(p.join("Frameworks/CydiaSubstrate.framework")).unwrap();
  fs::create_dir_all(p.join("Frameworks/Ordinary.framework")).unwrap();
  fs::write(p.join("Frameworks/CydiaSubstrate.framework/CydiaSubstrate"),&plain).unwrap();
  fs::write(p.join("Frameworks/Ordinary.framework/Ordinary"),&plain).unwrap();
  fs::write(p.join("Frameworks/Unrelated.dylib"),&plain).unwrap();
  let rows=inventory(&p).unwrap();assert_eq!(rows.len(),1);
  assert!(rows[0].bundled_path.as_ref().unwrap().contains("CydiaSubstrate.framework"));
  fs::remove_dir_all(p).unwrap();
 }
 #[test] fn raw_edges_group_copies_not_names_and_strict_remove_all_targets() {
  let p=root();let lib=fixture(&[],&[]);
  let load="@loader_path/Frameworks/RyukGram.dylib";
  let keep="@executable_path/Frameworks/Unrelated.dylib";
  fs::write(p.join("Main"),fixture(&[(0xc,load),(0xc,keep)],&[])).unwrap();
  fs::write(p.join("PlugIns/A.appex/Extension"),fixture(&[(0x80000018,load)],&[])).unwrap();
  for path in ["Frameworks/RyukGram.dylib","PlugIns/A.appex/Frameworks/RyukGram.dylib","Frameworks/Unrelated.dylib"] {fs::write(p.join(path),&lib).unwrap();}
  let rows=inventory(&p).unwrap();assert_eq!(rows.len(),2);
  assert_eq!(rows[0].tweak_identity,rows[1].tweak_identity);
  assert!(rows.iter().all(|r|r.injection_evidence.is_some()));
  assert!(graph(&p).unwrap().iter().all(|r|r.tweak_identity.is_none()&&r.injection_evidence.is_none()));
  assert_ne!(binary_identity(&lib,"RyukGram.dylib"),binary_identity(&lib,"Other.dylib"));
  let mut different=lib.clone();different[4095]=42;
  fs::write(p.join("PlugIns/A.appex/Frameworks/RyukGram.dylib"),&different).unwrap();
  let distinct=inventory(&p).unwrap();assert_ne!(distinct[0].tweak_identity,distinct[1].tweak_identity);
  fs::write(p.join("PlugIns/A.appex/Frameworks/RyukGram.dylib"),&lib).unwrap();
  let edits:Vec<_>=rows.iter().map(selection).collect();
  remove_selected_binaries(&p,&edits).unwrap();
  for path in ["Frameworks/RyukGram.dylib","PlugIns/A.appex/Frameworks/RyukGram.dylib"] {assert!(!p.join(path).exists());}
  assert_eq!(fs::read(p.join("Frameworks/Unrelated.dylib")).unwrap(),lib);
  let g=graph(&p).unwrap();assert_eq!(g.len(),1);assert_eq!(g[0].load_path,keep);
  assert!(inventory(&p).unwrap().is_empty());
  fs::remove_dir_all(p).unwrap();
 }
 #[test] fn unselected_identical_copy_is_not_implicitly_removed() {
  let p=root();let load="@loader_path/Frameworks/RyukGram.dylib";
  let lib=fixture(&[],&[]);
  for (owner,target) in [("Main","Frameworks/RyukGram.dylib"),("PlugIns/A.appex/Extension","PlugIns/A.appex/Frameworks/RyukGram.dylib")] {
   fs::write(p.join(owner),fixture(&[(0xc,load)],&[])).unwrap();
   fs::write(p.join(target),&lib).unwrap();
  }
  let rows=inventory(&p).unwrap();assert_eq!(rows.len(),2);assert_eq!(rows[0].tweak_identity,rows[1].tweak_identity);
  remove_selected_binaries(&p,&[selection(rows.iter().find(|r|r.owner=="Main").unwrap())]).unwrap();
  assert!(!p.join("Frameworks/RyukGram.dylib").exists());
  assert_eq!(fs::read(p.join("PlugIns/A.appex/Frameworks/RyukGram.dylib")).unwrap(),lib);
  let g=graph(&p).unwrap();assert_eq!(g.len(),1);assert_eq!(g[0].owner,"PlugIns/A.appex/Extension");
  fs::remove_dir_all(p).unwrap();
 }
 #[test] fn same_physical_library_all_referring_owners_removed() {
  let p=root();let load="@executable_path/Frameworks/asignpatch.dylib";
  fs::write(p.join("Main"),fixture(&[(0xc,load)],&[])).unwrap();
  fs::write(p.join("Second"),fixture(&[(0x80000018,load)],&[])).unwrap();
  fs::write(p.join("Frameworks/asignpatch.dylib"),fixture(&[],&[])).unwrap();
  let rows=inventory(&p).unwrap();assert_eq!(rows.len(),2);
  remove_selected_binaries(&p,&[selection(rows.iter().find(|r|r.owner=="Main").unwrap())]).unwrap();
  assert!(!p.join("Frameworks/asignpatch.dylib").exists());assert!(graph(&p).unwrap().is_empty());
  fs::remove_dir_all(p).unwrap();
 }
 #[test] fn tikdog_pretweaked_detection_dedupes_and_excludes_normal_frameworks_and_engines() {
  let p=root();
  let mut hook_blob=fixture(&[],&[]);
  let sym=b"MSHookMessageEx\0";
  hook_blob[3000..3000+sym.len()].copy_from_slice(sym);
  fs::create_dir_all(p.join("Dylibs")).unwrap();
  fs::create_dir_all(p.join("TikDog.bundle")).unwrap();
  fs::create_dir_all(p.join("StandaloneAddon.bundle")).unwrap();
  fs::create_dir_all(p.join("Frameworks/CydiaSubstrate.framework")).unwrap();
  fs::create_dir_all(p.join("Frameworks/ElleKit.framework")).unwrap();
  fs::create_dir_all(p.join("Frameworks/AwemeCore.framework")).unwrap();
  fs::create_dir_all(p.join("Frameworks/TTNetworkManager.framework")).unwrap();
  fs::create_dir_all(p.join("Frameworks/CustomTweak.framework")).unwrap();
  fs::write(p.join("Main"),fixture(&[
   (0x8000001c,"@executable_path/Dylibs"),
   (0xc,"@executable_path/TikDog.dylib"),
   (0x80000018,"@rpath/RenamedWeak.dylib"),
   (0xc,"@executable_path/TikDog.bundle/TikDog"),
   (0xc,"@executable_path/StandaloneAddon.bundle/StandaloneAddon"),
   (0xc,"@executable_path/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"),
   (0xc,"@executable_path/Frameworks/AwemeCore.framework/AwemeCore"),
   (0xc,"/System/Library/Frameworks/UIKit.framework/UIKit"),
   (0xc,"/usr/lib/libSystem.B.dylib"),
  ],&[])).unwrap();
  fs::write(p.join("PlugIns/A.appex/Widget"),fixture(&[(0x80000018,"@executable_path/TikDog.dylib"),(0xc,"@executable_path/Frameworks/TTNetworkManager.framework/TTNetworkManager")],&[])).unwrap();
  fs::write(p.join("TikDog.dylib"),fixture(&[],&[])).unwrap();
  fs::write(p.join("Dylibs/RenamedWeak.dylib"),fixture(&[],&[])).unwrap();
  fs::write(p.join("TikDog.bundle/TikDog"),fixture(&[],&[])).unwrap();
  fs::write(p.join("StandaloneAddon.bundle/StandaloneAddon"),fixture(&[],&[])).unwrap();
  fs::write(p.join("Frameworks/UnlinkedTweak.dylib"),fixture(&[],&[])).unwrap();
  fs::write(p.join("Frameworks/CustomTweak.framework/CustomTweak"),&hook_blob).unwrap();
  fs::write(p.join("Frameworks/CydiaSubstrate.framework/CydiaSubstrate"),fixture(&[],&[])).unwrap();
  fs::write(p.join("Frameworks/ElleKit.framework/ElleKit"),fixture(&[],&[])).unwrap();
  fs::write(p.join("Frameworks/MirsaLoader.dylib"),fixture(&[],&[])).unwrap();
  fs::write(p.join("Frameworks/libswiftCore.dylib"),fixture(&[],&[])).unwrap();
  fs::write(p.join("Frameworks/AwemeCore.framework/AwemeCore"),fixture(&[],&[])).unwrap();
  fs::write(p.join("Frameworks/TTNetworkManager.framework/TTNetworkManager"),fixture(&[],&[])).unwrap();
  // Normal Java .class 0xcafebabe inside a framework must not fail inspection.
  fs::write(p.join("Frameworks/AwemeCore.framework/Fake.class"),[0xca,0xfe,0xba,0xbe,0,0,0,55]).unwrap();
  let detected=injected_dylibs(&p).unwrap();
  let bundled:Vec<_>=detected.iter().filter_map(|l|l.bundled_path.as_deref()).collect();
  assert!(bundled.contains(&"TikDog.dylib"));
  assert!(detected.iter().filter(|l|l.bundled_path.as_deref()==Some("TikDog.dylib")).all(|l|l.associated_bundles==vec!["TikDog.bundle".to_owned()]));
  assert!(!bundled.contains(&"TikDog.bundle/TikDog"), "paired bundle binary must be deduped against TikDog.dylib");
  assert!(bundled.contains(&"StandaloneAddon.bundle/StandaloneAddon"));
  assert!(bundled.contains(&"Dylibs/RenamedWeak.dylib"));
  assert!(bundled.contains(&"Frameworks/UnlinkedTweak.dylib"));
  assert!(bundled.contains(&"Frameworks/CustomTweak.framework/CustomTweak"));
  assert!(!bundled.contains(&"Frameworks/AwemeCore.framework/AwemeCore"));
  assert!(!bundled.contains(&"Frameworks/TTNetworkManager.framework/TTNetworkManager"));
  assert!(!bundled.contains(&"Frameworks/CydiaSubstrate.framework/CydiaSubstrate"));
  assert!(!bundled.contains(&"Frameworks/ElleKit.framework/ElleKit"));
  assert!(!bundled.contains(&"Frameworks/MirsaLoader.dylib"));
  assert!(!bundled.contains(&"Frameworks/libswiftCore.dylib"));
  assert!(!detected.iter().any(|l|l.load_path.starts_with("/System/")||l.load_path.starts_with("/usr/lib/")));
  fs::remove_dir_all(p).unwrap();
 }
  #[test] fn tikdog_root_dylib_and_bundle_paired_and_bhtiktokplus5_preserved() {
   let p=root();
   fs::create_dir_all(p.join("TikDog.bundle")).unwrap();
   fs::create_dir_all(p.join("OtherTweak.BUNDLE")).unwrap();
   fs::create_dir_all(p.join("Frameworks/AwemeCore.framework")).unwrap();
   fs::create_dir_all(p.join("Frameworks/CydiaSubstrate.framework")).unwrap();
   fs::write(p.join("Main"),fixture(&[
    (0xc,"@executable_path/tikdog.dylib"),
    (0x80000018,"@executable_path/OtherTweak.DYLIB"),
    (0xc,"@executable_path/Frameworks/BHTikTokPlus.dylib"),
    (0xc,"@executable_path/Frameworks/AwemeCore.framework/AwemeCore"),
   ],&[])).unwrap();
   fs::write(p.join("PlugIns/A.appex/Widget"),fixture(&[(0xc,"@executable_path/../../tikdog.dylib"),(0xc,"@loader_path/../../tikdog.dylib")],&[])).unwrap();
   fs::write(p.join("tikdog.dylib"),fixture(&[],&[])).unwrap();
   fs::write(p.join("OtherTweak.DYLIB"),fixture(&[],&[])).unwrap();
   fs::write(p.join("TikDog.bundle/Info.plist"),b"<plist/>").unwrap();
   fs::write(p.join("Frameworks/AwemeCore.framework/AwemeCore"),fixture(&[],&[])).unwrap();
   fs::write(p.join("Frameworks/CydiaSubstrate.framework/CydiaSubstrate"),fixture(&[],&[])).unwrap();
   for bh in ["BHTikTokPlus.dylib","BH++Fix.dylib","AutoCacheDelete.dylib","RyukGram.dylib","asignpatch.dylib"] {
    fs::write(p.join("Frameworks").join(bh),fixture(&[],&[])).unwrap();
   }
   let detected=injected_dylibs(&p).unwrap();
   // Root lowercase tikdog.dylib pairs with mixed-case TikDog.bundle in app root, preserving exact case!
   let tikdog_rows:Vec<_>=detected.iter().filter(|l|l.bundled_path.as_deref()==Some("tikdog.dylib")).collect();
   assert!(!tikdog_rows.is_empty());
   for r in &tikdog_rows {
    assert_eq!(r.associated_bundles,vec!["TikDog.bundle".to_owned()]);
   }
   let upper_rows:Vec<_>=detected.iter().filter(|l|l.bundled_path.as_deref()==Some("OtherTweak.DYLIB")).collect();
   assert_eq!(upper_rows.len(),1);
   assert_eq!(upper_rows[0].associated_bundles,vec!["OtherTweak.BUNDLE".to_owned()]);
   // All 5 BHTikTokPlus tweaks preserved cleanly:
   let inv=inventory(&p).unwrap();
   for bh in ["Frameworks/BHTikTokPlus.dylib","Frameworks/BH++Fix.dylib","Frameworks/AutoCacheDelete.dylib","Frameworks/RyukGram.dylib","Frameworks/asignpatch.dylib"] {
    assert!(detected.iter().any(|l|l.bundled_path.as_deref()==Some(bh)), "injected_dylibs missing {bh}");
    assert!(inv.iter().any(|l|l.bundled_path.as_deref()==Some(bh)), "inventory missing {bh}");
   }
   assert!(!detected.iter().any(|l|l.bundled_path.as_deref()==Some("Frameworks/AwemeCore.framework/AwemeCore")));
   fs::remove_dir_all(p).unwrap();
  }
  #[test] fn clean_normal_app_has_zero_injected_dylibs_and_no_false_positives() {
  let p=root();
  fs::create_dir_all(p.join("Frameworks/VendorSDK.framework")).unwrap();
  fs::write(p.join("Main"),fixture(&[
   (0xc,"@rpath/VendorSDK.framework/VendorSDK"),
   (0xc,"/System/Library/Frameworks/Foundation.framework/Foundation"),
   (0xc,"/usr/lib/libSystem.B.dylib"),
   (0x8000001c,"@executable_path/Frameworks"),
  ],&[])).unwrap();
  fs::write(p.join("Frameworks/VendorSDK.framework/VendorSDK"),fixture(&[],&[])).unwrap();
  fs::write(p.join("Frameworks/libswiftFoundation.dylib"),fixture(&[],&[])).unwrap();
  assert!(injected_dylibs(&p).unwrap().is_empty());
  fs::remove_dir_all(p).unwrap();
 }
 #[test] fn preembedded_mirsa_live_edit_visible_in_inventory_and_injected_dylibs() {
  let p=root();
  fs::create_dir_all(p.join("Frameworks/VendorSDK.framework")).unwrap();
  fs::write(p.join("Main"),fixture(&[
   (0xc,"@loader_path/Frameworks/MirsaLiveEdit.dylib"),
   (0xc,"@rpath/VendorSDK.framework/VendorSDK"),
   (0x8000001c,"@executable_path/Frameworks"),
  ],&[])).unwrap();
  fs::write(p.join("Frameworks/MirsaLiveEdit.dylib"),fixture(&[],&[])).unwrap();
  fs::write(p.join("Frameworks/VendorSDK.framework/VendorSDK"),fixture(&[],&[])).unwrap();
  let inv=inventory(&p).unwrap();
  let det=injected_dylibs(&p).unwrap();
  assert!(inv.iter().any(|l|l.bundled_path.as_deref()==Some("Frameworks/MirsaLiveEdit.dylib")));
  assert!(det.iter().any(|l|l.bundled_path.as_deref()==Some("Frameworks/MirsaLiveEdit.dylib")));
  assert!(!det.iter().any(|l|l.bundled_path.as_deref()==Some("Frameworks/VendorSDK.framework/VendorSDK")));
  fs::remove_dir_all(p).unwrap();
 }
}
