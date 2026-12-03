use crate::{Result,install_protocol::{step,failure}};
use idevice::{provider::RsdProvider,services::rsd::RsdHandshake};
pub const BASE:&str="com.alaa.mirsa";
pub fn team_valid(s:&str)->bool{s.len()==10 && s.bytes().all(|b|b.is_ascii_alphanumeric())}
pub fn candidate(id:&str)->bool{id==BASE || id.strip_prefix(&format!("{BASE}.")).is_some_and(team_valid)}
// Source evidence: unsigned-ipa.yml assigns the Setup base ID; isideload
// 0.5.2 sideloader.rs appends exactly one selected team suffix. Signcheck's
// only supported form is the ten-character suffix accepted by test_install.
pub fn known_namespace_exclusion(id:&str)->bool{
 let setup="com.alaa.mirsa.setup";
 id==setup || id.strip_prefix(&format!("{setup}.")).is_some_and(team_valid)
 || id.strip_prefix("com.alaa.mirsa.signcheck.").is_some_and(|s|s.len()==10 && s.bytes().all(|b|b.is_ascii_uppercase()||b.is_ascii_digit()))
}
fn stop()->Box<dyn std::error::Error>{failure("install-preflight","IsolationError").into()}
pub fn installed_team(apps:&plist::Dictionary)->Result<String>{
 let id=validate(apps)?;Ok(apps[&id].as_dictionary().unwrap()["Entitlements"].as_dictionary().unwrap()["com.apple.developer.team-identifier"].as_string().unwrap().into())
}
pub fn validate(apps:&plist::Dictionary)->Result<String>{
 if apps.len()!=1{return Err(stop());}
 let(id,v)=apps.iter().next().ok_or_else(stop)?;
 if !candidate(id){return Err(stop());}
 let team=v.as_dictionary().and_then(|m|m.get("Entitlements")).and_then(plist::Value::as_dictionary).and_then(|e|e.get("com.apple.developer.team-identifier")).and_then(plist::Value::as_string).filter(|s|team_valid(s)).ok_or_else(stop)?;
 if id!=BASE && id.strip_prefix(&format!("{BASE}."))!=Some(team){return Err(stop());}
 // A legacy AppIdentifierPrefix is a separate unsupported layout, not a team mismatch.
 let main_e=v.as_dictionary().and_then(|m|m.get("Entitlements")).and_then(plist::Value::as_dictionary).ok_or_else(stop)?;
 let main_appid=main_e.get("application-identifier").and_then(plist::Value::as_string).ok_or_else(stop)?;
 if main_appid!=format!("{team}.{id}"){
  if let Some(prefix)=main_appid.strip_suffix(&format!(".{id}")){
   if team_valid(prefix) && prefix!=team{return Err(failure("install-preflight","UnsupportedAppIdentifierPrefix").into());}
  }
  return Err(stop());
 }
 fn component(v:&plist::Value,id:&str,team:&str,group:&str,profile_bundle:&str)->bool{
  let Some(m)=v.as_dictionary()else{return false};let Some(e)=m.get("Entitlements").and_then(plist::Value::as_dictionary)else{return false};
  if m.get("CFBundleIdentifier").and_then(plist::Value::as_string)!=Some(id) || e.get("com.apple.developer.team-identifier").and_then(plist::Value::as_string)!=Some(team) || e.get("application-identifier").and_then(plist::Value::as_string)!=Some(format!("{team}.{profile_bundle}").as_str()) || e.get("get-task-allow").and_then(plist::Value::as_boolean).is_none(){return false;}
  if m.get("TeamIdentifier").is_some_and(|t|t.as_string()!=Some(team)){return false;}
  let exact=|key:&str,value:&str|e.get(key).and_then(plist::Value::as_array).is_some_and(|a|a.len()==1 && a[0].as_string()==Some(value));
  if !exact("com.apple.security.application-groups",group) || !exact("keychain-access-groups",&format!("{team}.{profile_bundle}")){return false;}
  let Some(c)=m.get("GroupContainers").and_then(plist::Value::as_dictionary)else{return false};
  c.len()==1 && c.get(group).and_then(plist::Value::as_string).is_some_and(|s|!s.is_empty())
 }
 let group=format!("group.{id}");
 if !component(v,id,team,&group,id){return Err(stop());}
 let plugins=v.as_dictionary().and_then(|m|m.get("PlugIns")).and_then(plist::Value::as_dictionary).ok_or_else(stop)?;
 if plugins.len()!=1{return Err(stop());}
 for v in plugins.values(){
  let m=v.as_dictionary().ok_or_else(stop)?;
  let ext_id=m.get("CFBundleIdentifier").and_then(plist::Value::as_string).ok_or_else(stop)?;
  // Source-backed Live Activity roles only; never infer the actual bundle ID.
  if ext_id!=format!("{id}.liveactivity") && ext_id!=format!("{id}.setup.liveactivity"){return Err(stop());}
  let ext_e=m.get("Entitlements").and_then(plist::Value::as_dictionary).ok_or_else(stop)?;
  // Setup ReuseMain uses the entire main entitlements dictionary verbatim.
  let profile_bundle=if ext_e==main_e{id.as_str()}else{ext_id};
  if !component(v,ext_id,team,&group,profile_bundle){return Err(stop());}
 }
 Ok(id.clone())
}
pub fn select_target(expected:&plist::Dictionary,apps:&plist::Dictionary)->Result<String>{
 if expected.get("catalog_complete").and_then(plist::Value::as_boolean)!=Some(true) || expected.get("apps").and_then(plist::Value::as_dictionary)!=Some(apps){return Err(stop());}
 let selected=expected.get("selected_team").and_then(plist::Value::as_string).filter(|s|team_valid(s)).ok_or_else(stop)?;
 let target=if apps.is_empty(){format!("{BASE}.{selected}")}else{
 let id=validate(apps)?;if installed_team(apps)?!=selected{return Err(stop());}id};
 if expected.get("target_bundle").and_then(plist::Value::as_string)!=Some(target.as_str()){return Err(stop());}
 Ok(target)
}
pub async fn lookup(rsd:&RsdHandshake,provider:&mut impl RsdProvider)->Result<plist::Dictionary>{
 use idevice::{RsdService,installation_proxy::InstallationProxyClient};
 let service=rsd.services.get("com.apple.mobile.installation_proxy.shim.remote").ok_or_else(||failure("install-service","MissingService"))?;
 if service.port==0 || service.uses_remote_xpc{return Err(failure("install-service","UnsupportedService").into());}
 let stream=step("install-proxy-connect",provider.connect_to_service_port(service.port)).await?;
 let mut p=step("install-proxy-checkin",<InstallationProxyClient as RsdService>::from_stream(stream)).await?;
 let s=idevice::IdeviceService::get_socket(&mut p).ok_or_else(||failure("install-preflight","TransportError"))?;
 Ok(crate::install_protocol::lookup_catalog(s.as_mut()).await?)
}
pub async fn preflight(rsd:&RsdHandshake,provider:&mut impl RsdProvider,udid:&str,output:&str)->Result<()> {
 use std::{fs::OpenOptions,io::Write,os::unix::fs::OpenOptionsExt};
 let apps=lookup(rsd,provider).await?;if !apps.is_empty(){validate(&apps)?;}
 let mut d=plist::Dictionary::new();d.insert("udid".into(),udid.into());d.insert("apps".into(),apps.into());d.insert("catalog_complete".into(),true.into());
 let mut b=vec![];plist::to_writer_xml(&mut b,&d)?;if b.len()>65536{return Err(stop());}let mut f=OpenOptions::new().write(true).create_new(true).mode(0o600).open(output)?;f.write_all(&b)?;f.sync_all()?;Ok(())
}
pub async fn install(rsd:&RsdHandshake,provider:&mut impl RsdProvider,udid:&str,ipa:&str,snapshot:&str)->Result<()> {
 let m=std::fs::symlink_metadata(snapshot)?;
 if !m.is_file()||m.len()>65536 {return Err(failure("install-preflight","LocalValidationError").into());}
 let expected:plist::Dictionary=plist::from_bytes(&std::fs::read(snapshot)?)?;
 if expected.get("udid").and_then(plist::Value::as_string)!=Some(udid){return Err(stop());}
 let apps=lookup(rsd,provider).await?;let id=select_target(&expected,&apps)?;
 crate::test_install::install_core(rsd,provider,ipa,&id,Some(&apps),Some(snapshot)).await
}
#[cfg(test)]mod tests{
 use super::*;
 fn component(id:&str,team:&str,group:&str)->plist::Value{
  let mut e=plist::Dictionary::new();
  for(k,v)in [("application-identifier",format!("{team}.{id}")),("com.apple.developer.team-identifier",team.into())]{e.insert(k.into(),v.into());}
  e.insert("get-task-allow".into(),true.into());
  e.insert("keychain-access-groups".into(),vec![plist::Value::String(format!("{team}.{id}"))].into());
  e.insert("com.apple.security.application-groups".into(),vec![plist::Value::String(group.into())].into());
  let mut c=plist::Dictionary::new();c.insert(group.into(),"/private/synthetic".into());
  let mut m=plist::Dictionary::new();m.insert("CFBundleIdentifier".into(),id.into());m.insert("Entitlements".into(),e.into());m.insert("GroupContainers".into(),c.into());m.into()
 }
 fn app(team:&str,suffix:bool)->plist::Dictionary{
  let id=if suffix{format!("{BASE}.{team}")}else{BASE.into()};let group=format!("group.{id}");let mut a=component(&id,team,&group);
  let mut p=plist::Dictionary::new();p.insert("plugin".into(),component(&format!("{id}.liveactivity"),team,&group));
  a.as_dictionary_mut().unwrap().insert("PlugIns".into(),p.into());let mut d=plist::Dictionary::new();d.insert(id,a);d
 }
 fn metadata(a:&mut plist::Dictionary)->&mut plist::Dictionary{a.iter_mut().next().unwrap().1.as_dictionary_mut().unwrap()}
 fn state(apps:&plist::Dictionary,team:&str)->plist::Dictionary{
  let mut s=plist::Dictionary::new();s.insert("catalog_complete".into(),true.into());s.insert("apps".into(),apps.clone().into());s.insert("selected_team".into(),team.into());s.insert("target_bundle".into(),if apps.is_empty(){format!("{BASE}.{team}")}else{apps.keys().next().unwrap().clone()}.into());s
 }
 fn response(apps:plist::Dictionary)->plist::Dictionary{let mut d=plist::Dictionary::new();d.insert("LookupResult".into(),apps.into());d}
 fn extension(a:&mut plist::Dictionary)->&mut plist::Dictionary{metadata(a).get_mut("PlugIns").unwrap().as_dictionary_mut().unwrap().iter_mut().next().unwrap().1.as_dictionary_mut().unwrap()}
 fn reuse(role:&str)->plist::Dictionary{
  let mut a=app("Ab12Cd34E5",true);let id=a.keys().next().unwrap().clone();
  let e=metadata(&mut a)["Entitlements"].clone();
  let ext=extension(&mut a);ext.insert("CFBundleIdentifier".into(),format!("{id}.{role}").into());ext.insert("Entitlements".into(),e);a
 }
 #[test]fn setup_reuse_main_exact_dictionary_for_both_roles(){
  for role in ["liveactivity","setup.liveactivity"]{let a=reuse(role);assert!(validate(&a).is_ok());assert!(select_target(&state(&a,"Ab12Cd34E5"),&a).is_ok());}
 }
 #[test]fn standard_extension_own_appid_supported_for_both_roles(){
  let mut a=app("Ab12Cd34E5",true);let id=a.keys().next().unwrap().clone();
  let replacement=component(&format!("{id}.setup.liveactivity"),"Ab12Cd34E5",&format!("group.{id}"));
  *extension(&mut a)=replacement.as_dictionary().unwrap().clone();assert!(validate(&a).is_ok());
 }
 #[test]fn shared_main_appid_requires_complete_equal_entitlements(){
  for role in ["liveactivity","setup.liveactivity"]{
   for key in ["get-task-allow","extra","keychain-access-groups","com.apple.security.application-groups","com.apple.developer.team-identifier","application-identifier"]{
    let mut a=reuse(role);let e=extension(&mut a).get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();
    e.insert(key.into(),if key=="get-task-allow"{false.into()}else{"wrong".into()});assert!(validate(&a).is_err(),"{role} {key}");
   }
   let mut a=reuse(role);extension(&mut a).get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap().remove("get-task-allow");assert!(validate(&a).is_err());
  }
 }
 #[test]fn shared_main_appid_rejects_arbitrary_role_and_metadata_conflict(){
  for role in ["evil","other.liveactivity","setup.liveactivity.evil"]{let a=reuse(role);assert!(validate(&a).is_err());}
  for key in ["TeamIdentifier","GroupContainers","CFBundleIdentifier"]{let mut a=reuse("setup.liveactivity");extension(&mut a).insert(key.into(),"wrong".into());assert!(validate(&a).is_err());}
 }
 #[test]fn legacy_main_prefix_is_explicitly_unsupported_and_catalog_preserves_class(){
  let mut a=app("Ab12Cd34E5",true);let id=a.keys().next().unwrap().clone();
  metadata(&mut a).get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap().insert("application-identifier".into(),format!("Z012345678.{id}").into());
  let err=validate(&a).unwrap_err();assert_eq!(err.downcast_ref::<crate::install_protocol::InstallFailure>().unwrap().class,"UnsupportedAppIdentifierPrefix");
  assert_eq!(crate::install_protocol::catalog_response(&response(a)).unwrap_err().class,"UnsupportedAppIdentifierPrefix");
 }
 #[test]fn invalid_main_appids_remain_isolation_not_legacy(){
  for val in ["", "wrong", "BAD.com.alaa.mirsa.Ab12Cd34E5","Z012345678.other"]{
   let mut a=app("Ab12Cd34E5",true);metadata(&mut a).get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap().insert("application-identifier".into(),val.into());
   assert_eq!(validate(&a).unwrap_err().downcast_ref::<crate::install_protocol::InstallFailure>().unwrap().class,"IsolationError");
  }
 }
 #[test]fn shared_extension_crossprefix_never_supported(){
  let mut a=reuse("setup.liveactivity");let id=a.keys().next().unwrap().clone();
  extension(&mut a).get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap().insert("application-identifier".into(),format!("Z012345678.{id}").into());assert!(validate(&a).is_err());
 }

 #[test]fn arbitrary_teams_and_unsuffixed_are_valid(){for t in ["Ab12Cd34E5","Z012345678","S72V3W2Y49"]{for suffix in [true,false]{let a=app(t,suffix);assert!(validate(&a).is_ok());assert_eq!(installed_team(&a).unwrap(),t);assert!(select_target(&state(&a,t),&a).is_ok());}}}
 #[test]fn candidates_are_exact_not_substrings(){for id in ["com.alaa.mirsa.setup","com.alaa.mirsa.signcheck.A123456789","app.mirsa.katvoice","com.alaa.mirsa.A123456789.liveactivity","xcom.alaa.mirsa","com.alaa.mirsa.A12345678!"]{assert!(!candidate(id));}}
 #[test]fn optional_team_metadata_absent_ok_contradiction_stops(){for value in [plist::Value::String("OtherTeam0".into()),plist::Value::Array(vec![]),true.into()]{let mut a=app("Ab12Cd34E5",true);metadata(&mut a).insert("TeamIdentifier".into(),value);assert!(validate(&a).is_err());}let mut a=app("Ab12Cd34E5",true);metadata(&mut a).insert("TeamIdentifier".into(),"Ab12Cd34E5".into());assert!(validate(&a).is_ok());}
 #[test]fn partial_metadata_missing_or_wrong_fields_stops(){for field in ["Entitlements","GroupContainers","PlugIns","CFBundleIdentifier"]{let mut a=app("Ab12Cd34E5",true);metadata(&mut a).remove(field);assert!(validate(&a).is_err());}for field in ["application-identifier","com.apple.developer.team-identifier","com.apple.security.application-groups","keychain-access-groups","get-task-allow"]{let mut a=app("Ab12Cd34E5",true);metadata(&mut a).get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap().remove(field);assert!(validate(&a).is_err());}}
 #[test]fn suffix_must_equal_entitlement_and_selected_team(){let a=app("Ab12Cd34E5",true);assert!(select_target(&state(&a,"Z012345678"),&a).is_err());let mut a=a;let value=a.remove(&format!("{BASE}.Ab12Cd34E5")).unwrap();a.insert(format!("{BASE}.Z012345678"),value);assert!(validate(&a).is_err());}
 #[test]fn exact_groups_and_keychains_not_prefixes(){for(key,value)in [("com.apple.security.application-groups","group.com.alaa.mirsa"),("com.apple.security.application-groups","group.com.alaa.mirsa.Ab12Cd34E5.evil"),("keychain-access-groups","Ab12Cd34E5.other")]{let mut a=app("Ab12Cd34E5",true);metadata(&mut a).get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap().insert(key.into(),vec![plist::Value::String(value.into())].into());assert!(validate(&a).is_err());}}
 #[test]fn extension_identity_and_groups_strict(){for key in ["CFBundleIdentifier","TeamIdentifier"]{let mut a=app("Ab12Cd34E5",true);let p=metadata(&mut a).get_mut("PlugIns").unwrap().as_dictionary_mut().unwrap().iter_mut().next().unwrap().1.as_dictionary_mut().unwrap();p.insert(key.into(),"Wrong".into());assert!(validate(&a).is_err());}}
 #[test]fn fresh_requires_complete_catalog_and_selected_target(){let a=plist::Dictionary::new();let s=state(&a,"Ab12Cd34E5");assert_eq!(select_target(&s,&a).unwrap(),"com.alaa.mirsa.Ab12Cd34E5");for field in ["catalog_complete","selected_team","target_bundle","apps"]{let mut bad=s.clone();bad.remove(field);assert!(select_target(&bad,&a).is_err());}let mut bad=s;bad.insert("target_bundle".into(),BASE.into());assert!(select_target(&bad,&a).is_err());}
 #[test]fn catalog_empty_valid_not_failed_or_partial(){assert!(crate::install_protocol::catalog_response(&response(plist::Dictionary::new())).unwrap().is_empty());for key in ["Error","ErrorDescription","CurrentList","CurrentIndex","CurrentAmount","Total","Status"]{let mut d=response(plist::Dictionary::new());d.insert(key.into(),"Partial".into());assert!(crate::install_protocol::catalog_response(&d).is_err());}assert!(crate::install_protocol::catalog_response(&plist::Dictionary::new()).is_err());}
 #[test]fn catalog_filters_only_after_all_metadata_validates(){let mut a=app("Ab12Cd34E5",true);let mut unrelated=plist::Dictionary::new();unrelated.insert("CFBundleIdentifier".into(),"com.apple.other".into());a.insert("com.apple.other".into(),unrelated.into());assert_eq!(crate::install_protocol::catalog_response(&response(a.clone())).unwrap().len(),1);a.insert("com.apple.other".into(),false.into());assert!(crate::install_protocol::catalog_response(&response(a)).is_err());}
 #[test]fn ambiguous_and_partial_candidates_never_fresh(){let mut a=app("Ab12Cd34E5",true);a.extend(app("Z012345678",true));assert!(crate::install_protocol::catalog_response(&response(a)).is_err());let mut a=plist::Dictionary::new();let mut m=plist::Dictionary::new();m.insert("CFBundleIdentifier".into(),BASE.into());a.insert(BASE.into(),m.into());assert!(crate::install_protocol::catalog_response(&response(a)).is_err());}
 #[tokio::test]async fn catalog_wire_unfiltered_bounded_request_and_error(){
  use tokio::io::{AsyncReadExt,AsyncWriteExt};
  let(mut client,mut server)=tokio::io::duplex(128);
  let task=async{let n=server.read_u32().await.unwrap();let mut b=vec![0;n as usize];server.read_exact(&mut b).await.unwrap();let d:plist::Dictionary=plist::from_bytes(&b).unwrap();assert_eq!(d["Command"].as_string(),Some("Lookup"));assert!(!d["ClientOptions"].as_dictionary().unwrap().contains_key("BundleIDs"));assert_eq!(d["ClientOptions"].as_dictionary().unwrap()["ApplicationType"].as_string(),Some("User"));let mut b=vec![];plist::to_writer_xml(&mut b,&response(plist::Dictionary::new())).unwrap();server.write_u32(b.len()as u32).await.unwrap();server.write_all(&b).await.unwrap();};
  let(r,_)=tokio::join!(crate::install_protocol::lookup_catalog(&mut client),task);assert!(r.unwrap().is_empty());
  let(mut client,mut server)=tokio::io::duplex(1024);let task=async{let n=server.read_u32().await.unwrap();let mut b=vec![0;n as usize];server.read_exact(&mut b).await.unwrap();server.write_u32(16*1024*1024+1).await.unwrap();};let(r,_)=tokio::join!(crate::install_protocol::lookup_catalog(&mut client),task);assert!(r.is_err());
 }
}
#[cfg(test)]mod namespace_tests{
 use super::*;
 fn catalog(ids:&[&str])->plist::Dictionary{
  let mut all=plist::Dictionary::new();
  for id in ids{let mut m=plist::Dictionary::new();m.insert("CFBundleIdentifier".into(),(*id).into());all.insert((*id).into(),m.into());}
  let mut d=plist::Dictionary::new();d.insert("LookupResult".into(),all.into());d
 }
 #[test]fn unknown_mirsa_namespace_cannot_be_fresh(){
  for id in ["com.alaa.mirsa.BAD","com.alaa.mirsa.","com.alaa.mirsa.evil","com.alaa.mirsa.A123456789.evil","com.alaa.mirsa.setup.evil","com.alaa.mirsa.setup.A123456789.evil","com.alaa.mirsa.signcheck","com.alaa.mirsa.signcheck.BAD","com.alaa.mirsa.signcheck.A123456789.evil","com.alaa.mirsa.liveactivity","com.alaa.mirsa.katvoice"]{
   let err=crate::install_protocol::catalog_response(&catalog(&[id])).unwrap_err();assert_eq!(err.class,"IsolationError","{id}");
  }
 }
 #[test]fn explicit_source_verified_exclusions_only(){
  for id in ["com.alaa.mirsa.setup","com.alaa.mirsa.setup.A123456789","com.alaa.mirsa.setup.ab12345678","com.alaa.mirsa.signcheck.A123456789"]{
   assert!(known_namespace_exclusion(id),"{id}");assert!(crate::install_protocol::catalog_response(&catalog(&[id])).unwrap().is_empty(),"{id}");
  }
 }
 #[test]fn arbitrary_lowercase_team_is_candidate_not_exclusion(){
  assert!(candidate("com.alaa.mirsa.ab12345678"));
  assert!(!known_namespace_exclusion("com.alaa.mirsa.ab12345678"));
  // Deliberately incomplete candidate metadata must STOP, not become fresh.
  assert!(crate::install_protocol::catalog_response(&catalog(&["com.alaa.mirsa.ab12345678"])).is_err());
 }
 #[test]fn unrelated_katvoice_namespace_is_safe_to_ignore(){
  assert!(crate::install_protocol::catalog_response(&catalog(&["app.mirsa.katvoice","com.alaa.katvoice"])).unwrap().is_empty());
 }
 #[test]fn known_exclusion_cannot_mask_unknown_main_namespace(){
  assert!(crate::install_protocol::catalog_response(&catalog(&["com.alaa.mirsa.setup.A123456789","com.alaa.mirsa.signcheck.A123456789","com.alaa.mirsa.BAD"])).is_err());
 }
 #[test]fn signcheck_exclusion_preserves_actual_standalone_policy(){
  for id in ["com.alaa.mirsa.signcheck.A123456789","com.alaa.mirsa.signcheck.ab12345678","com.alaa.mirsa.signcheck","com.alaa.mirsa.signcheck.A12345678"]{assert_eq!(known_namespace_exclusion(id),crate::test_install::allowed(id));}
 }
}
