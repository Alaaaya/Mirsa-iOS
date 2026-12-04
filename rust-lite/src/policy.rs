use std::{collections::HashMap,path::Path};
use plist::{Dictionary,Value};
pub(crate) struct OwnIdentity {pub team:String,pub prefix:String}
pub(crate) struct Plan {pub bundle:String,pub groups:Vec<String>,pub extensions:Vec<String>,pub installed:bool}
fn string<'a>(d:&'a Dictionary,k:&str)->Option<&'a str>{d.get(k)?.as_string()}
pub(crate) fn own_identity()->Result<OwnIdentity,String>{
 let exe=std::env::current_exe().map_err(|e|e.to_string())?;
 let bytes=std::fs::read(exe.parent().ok_or("No app directory")?.join("embedded.mobileprovision")).map_err(|e|format!("Setup profile missing: {e}"))?;
 let profile=apple_codesign_quick::ProvisioningProfile::parse(&bytes).map_err(|e|e.to_string())?;
 let ent=profile.entitlements();
 let team=string(ent,"com.apple.developer.team-identifier").ok_or("Setup profile missing team")?.to_owned();
 let prefix=profile.plist().get("ApplicationIdentifierPrefix").and_then(Value::as_array).and_then(|a|a.first()).and_then(Value::as_string).ok_or("Setup profile missing App ID prefix")?.to_owned();
 Ok(OwnIdentity{team,prefix})
}
pub(crate) fn installed_plan(apps:&HashMap<String,Value>,own:&OwnIdentity)->Result<Plan,String>{
 let canonical="com.alaa.mirsa";
 let qualified=format!("{canonical}.{}",own.team);
 let mut found=Vec::new();
 for (id,v) in apps {
   let qualified_candidate=id.strip_prefix("com.alaa.mirsa.").is_some_and(|s|s.len()==10&&s.bytes().all(|b|b.is_ascii_uppercase()||b.is_ascii_digit()));
   if id!=canonical && id!=&qualified && !qualified_candidate {continue}
   let d=v.as_dictionary().ok_or("Malformed installed app metadata")?;
   if string(d,"CFBundleIdentifier")!=Some(id.as_str()){return Err("Inconsistent installed bundle identity".into())}
   let ent=d.get("Entitlements").and_then(Value::as_dictionary).ok_or("Installed Mirsa entitlements unavailable")?;
   if string(ent,"com.apple.developer.team-identifier")!=Some(own.team.as_str()){return Err("Installed Mirsa belongs to another team".into())}
   let aid=string(ent,"application-identifier").ok_or("Installed application identifier missing")?;
   if aid!=format!("{}.{}",own.prefix,id){return Err("Installed Mirsa App ID prefix mismatch".into())}
   let groups=ent.get("keychain-access-groups").and_then(Value::as_array).ok_or("Installed keychain groups unavailable")?.iter().map(|v|v.as_string().map(str::to_owned).ok_or("Malformed keychain group".to_string())).collect::<Result<Vec<_>,_>>()?;
   let extensions=d.get("PlugInKitPlugins").and_then(Value::as_dictionary).map(|p|p.keys().cloned().collect()).unwrap_or_default();
   found.push(Plan{bundle:id.clone(),groups,extensions,installed:true});
 }
 if found.len()>1{return Err("Ambiguous installed Mirsa apps".into())}
 let mut p=found.pop().unwrap_or(Plan{bundle:qualified,groups:vec![],extensions:vec![],installed:false});
 let common=format!("{}.com.alaa.mirsa.shared",own.prefix);
 if !p.groups.contains(&common){p.groups.push(common)}
 Ok(p)
}
pub(crate) fn rewrite(app:&Path,plan:&Plan)->Result<(),String>{
 let info_path=app.join("Info.plist");
 let mut info=Value::from_file(&info_path).map_err(|e|e.to_string())?.into_dictionary().ok_or("Invalid Info.plist")?;
 let old=string(&info,"CFBundleIdentifier").ok_or("Missing main bundle ID")?.to_owned();
 if !(old=="com.alaa.mirsa" || old.strip_prefix("com.alaa.mirsa.").is_some_and(|s|!s.is_empty()&&!s.contains('.'))){return Err("Input is not the full Mirsa app".into())}
 let plugins=app.join("PlugIns");
 if plugins.exists(){
 for entry in std::fs::read_dir(plugins).map_err(|e|e.to_string())?{
  let path=entry.map_err(|e|e.to_string())?.path();
  if path.extension().and_then(|v|v.to_str())!=Some("appex"){continue}
  let p=path.join("Info.plist"); let mut d=Value::from_file(&p).map_err(|e|e.to_string())?.into_dictionary().ok_or("Invalid extension plist")?;
  let id=string(&d,"CFBundleIdentifier").ok_or("Extension ID missing")?;
  let suffix=id.strip_prefix(&(old.clone()+".")).ok_or("Unmappable extension identity")?;
  let matching:Vec<_>=plan.extensions.iter().filter(|x|x.ends_with(&format!(".{suffix}"))|| (suffix=="liveactivity"&&x.ends_with(".setup.liveactivity"))).collect();
  if matching.len()>1{return Err("Ambiguous installed extension".into())}
  let new=match matching.first(){Some(s)=>(*s).clone(),None if !plan.installed=>format!("{}.{suffix}",plan.bundle),None=>return Err("Installed extension mapping missing".into())};
  d.insert("CFBundleIdentifier".into(),new.into()); Value::Dictionary(d).to_file_xml(p).map_err(|e|e.to_string())?;
 }}
 info.insert("CFBundleIdentifier".into(),plan.bundle.clone().into()); Value::Dictionary(info).to_file_xml(info_path).map_err(|e|e.to_string())
}
#[cfg(test)] mod tests {
 use super::*;
 fn own()->OwnIdentity{OwnIdentity{team:"TEAM".into(),prefix:"PREFIX".into()}}
 #[test] fn verified_absent_fresh(){let p=installed_plan(&HashMap::new(),&own()).unwrap();assert_eq!(p.bundle,"com.alaa.mirsa.TEAM");}
 #[test] fn setup_not_target(){let mut m=HashMap::new();m.insert("com.alaa.mirsa.setup".into(),Value::Boolean(true));assert_eq!(installed_plan(&m,&own()).unwrap().bundle,"com.alaa.mirsa.TEAM");}
 #[test] fn malformed_lookup_row_rejected(){let mut m=HashMap::new();m.insert("com.alaa.mirsa".into(),Value::Boolean(true));assert!(installed_plan(&m,&own()).is_err());}
}
#[cfg(test)] mod identity_regressions {
 use super::*;
 fn own()->OwnIdentity{OwnIdentity{team:"A1B2C3D4E5".into(),prefix:"P1R2E3F4I5".into()}}
 fn row(id:&str)->Value{
  let mut e=Dictionary::new();e.insert("com.apple.developer.team-identifier".into(),own().team.into());e.insert("application-identifier".into(),format!("{}.{}",own().prefix,id).into());e.insert("keychain-access-groups".into(),Value::Array(vec!["P1R2E3F4I5.old.group".into()]));
  let mut d=Dictionary::new();d.insert("CFBundleIdentifier".into(),id.into());d.insert("Entitlements".into(),e.into());d.into()
 }
 #[test] fn normal_update_preserves_identity_and_groups(){let mut apps=HashMap::new();apps.insert("com.alaa.mirsa".into(),row("com.alaa.mirsa"));let p=installed_plan(&apps,&own()).unwrap();assert_eq!(p.bundle,"com.alaa.mirsa");assert!(p.groups.contains(&"P1R2E3F4I5.old.group".into()));assert!(p.groups.contains(&"P1R2E3F4I5.com.alaa.mirsa.shared".into()));}
 #[test] fn ambiguity_never_fresh(){let mut apps=HashMap::new();for id in ["com.alaa.mirsa","com.alaa.mirsa.A1B2C3D4E5"]{apps.insert(id.into(),row(id));}assert!(installed_plan(&apps,&own()).is_err());}
 #[test] fn foreign_team_never_fresh(){let mut apps=HashMap::new();let id="com.alaa.mirsa.X1X2X3X4X5";let mut v=row(id).into_dictionary().unwrap();let ent=v.get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();ent.insert("com.apple.developer.team-identifier".into(),"X1X2X3X4X5".into());apps.insert(id.into(),v.into());assert!(installed_plan(&apps,&own()).is_err());}
}
