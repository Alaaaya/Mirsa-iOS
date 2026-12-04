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

pub fn safe_bundle(id:&str)->bool{
 id.len()<=255 && id.contains('.') && id.split('.').all(|part|!part.is_empty() && part.bytes().all(|b|b.is_ascii_alphanumeric()||b"_-".contains(&b)))
}
pub fn installed_team(apps:&plist::Dictionary)->Result<String>{
 let id=validate(apps)?;let m=apps[&id].as_dictionary().unwrap();
 if let Some(t)=m.get("Entitlements").and_then(plist::Value::as_dictionary).and_then(|e|e.get("com.apple.developer.team-identifier")).and_then(plist::Value::as_string).filter(|s|team_valid(s)){return Ok(t.into());}
 Ok(id.strip_prefix(&format!("{BASE}.")).filter(|t|team_valid(t)).unwrap_or("").into())
}
fn reject(reason:&'static str,component:&'static str,team:&'static str)->Box<dyn std::error::Error>{
 crate::install_protocol::preflight_failure(reason,component,team).into()
}
pub fn validate(apps:&plist::Dictionary)->Result<String>{
 if apps.len()!=1{return Err(reject("candidate-count","catalog","unavailable"));}
 let(id,v)=apps.iter().next().unwrap();
 if !candidate(id) || !safe_bundle(id){return Err(reject("candidate-identity","main","unavailable"));}
 let main=v.as_dictionary().ok_or_else(||reject("metadata-dictionary","main","unavailable"))?;
 // Artifact-to-installed extension compatibility is decided by the artifact mapper.
 let empty=plist::Dictionary::new();
 let plugins=main.get("PlugIns").and_then(plist::Value::as_dictionary).unwrap_or(&empty);
 // Extension catalog entries are optional hints. The pinned artifact mapper
 // ignores malformed, duplicate and unmatched hints and derives signing IDs.
 if !plugins.is_empty(){std::eprintln!("MIRSA_PREFLIGHT_WARN_V1 reason=identity-policy-relaxed component=main team=unavailable");}
 Ok(id.clone())
}
pub fn select_target(expected:&plist::Dictionary,apps:&plist::Dictionary)->Result<String>{
 if !apps.is_empty(){return validate(apps);}
 if expected.get("catalog_complete").and_then(plist::Value::as_boolean)!=Some(true){return Err(reject("catalog-incomplete","catalog","unavailable"));}
 let selected=expected.get("selected_team").and_then(plist::Value::as_string).filter(|s|team_valid(s)).ok_or_else(||reject("selected-team","catalog","invalid"))?;
 Ok(format!("{BASE}.{selected}"))
}
pub fn lookup_failure(e:crate::install_protocol::InstallFailure)->crate::install_protocol::InstallFailure{
 if e.preflight.is_some(){return e;}
 let reason=match e.class{"MalformedResponse"=>"lookup-malformed","ResponseLimit"=>"lookup-limit","TimeoutError"=>"lookup-timeout",_=>"lookup-failed"};
 crate::install_protocol::preflight_failure(reason,"catalog","unavailable")
}
pub async fn lookup(rsd:&RsdHandshake,provider:&mut impl RsdProvider)->Result<plist::Dictionary>{
 use idevice::{RsdService,installation_proxy::InstallationProxyClient};
 let service=rsd.services.get("com.apple.mobile.installation_proxy.shim.remote").ok_or_else(||failure("install-service","MissingService"))?;
 if service.port==0 || service.uses_remote_xpc{return Err(failure("install-service","UnsupportedService").into());}
 let stream=step("install-proxy-connect",provider.connect_to_service_port(service.port)).await?;
 let mut p=step("install-proxy-checkin",<InstallationProxyClient as RsdService>::from_stream(stream)).await?;
 let s=idevice::IdeviceService::get_socket(&mut p).ok_or_else(||failure("install-preflight","TransportError"))?;
 Ok(crate::install_protocol::lookup_catalog(s.as_mut()).await.map_err(lookup_failure)?)
}
// Keep only identity hints consumed by update.py. Catalog paths, icons,
// containers and unrelated entitlement payloads are not signing authority.
// Preserve application-identifier for Setup ReuseMain profile selection.
pub fn compact_component(m:&plist::Dictionary)->plist::Dictionary{
 let mut out=plist::Dictionary::new();
 for k in ["CFBundleIdentifier","Path","BundlePath","CFBundleExecutable"]{
  if let Some(v)=m.get(k).and_then(plist::Value::as_string).filter(|s|s.len()<=4096){out.insert(k.into(),v.into());}
 }
 if let Some(e)=m.get("Entitlements").and_then(plist::Value::as_dictionary){
  let mut ent=plist::Dictionary::new();
  for k in ["application-identifier","com.apple.developer.team-identifier"]{
   if let Some(v)=e.get(k).and_then(plist::Value::as_string).filter(|s|s.len()<=4096){ent.insert(k.into(),v.into());}
  }
  // Keychain/app groups decide which saved Keychain items the update can read;
  // the installer copies them exactly when the profile allows (bounded string lists).
  for k in ["keychain-access-groups","com.apple.security.application-groups"]{
   if let Some(a)=e.get(k).and_then(plist::Value::as_array).filter(|a|!a.is_empty()&&a.len()<=32){
    let v:Vec<plist::Value>=a.iter().filter_map(|x|x.as_string()).filter(|s|!s.is_empty()&&s.len()<=255).map(|s|plist::Value::String(s.into())).collect();
    if v.len()==a.len(){ent.insert(k.into(),plist::Value::Array(v));}
   }
  }
  out.insert("Entitlements".into(),ent.into());
 }
 out
}
pub fn snapshot_bytes(apps:&plist::Dictionary,udid:&str)->Result<Vec<u8>>{
 let mut compact=plist::Dictionary::new();
 if !apps.is_empty(){
  let id=validate(apps)?;let main=apps[&id].as_dictionary().unwrap();let mut m=compact_component(main);
  if let Some(plugins)=main.get("PlugIns").and_then(plist::Value::as_dictionary){
   let mut hints=plist::Dictionary::new();
   for (key,v) in plugins{
    if key.len()>4096{continue;}
    if let Some(e)=v.as_dictionary(){
     let mut hint=compact_component(e);
     let ent=e.get("Entitlements").and_then(plist::Value::as_dictionary);
     let main_ent=main.get("Entitlements").and_then(plist::Value::as_dictionary);
     let shared=ent.is_none_or(|v|v.is_empty()) || ent==main_ent;
     hint.insert("_mirsa_entitlements_equal_main".into(),shared.into());
     hints.insert(key.clone(),hint.into());
    }
   }
   m.insert("PlugIns".into(),hints.into());
  }
  compact.insert(id,m.into());
 }
 let mut d=plist::Dictionary::new();d.insert("udid".into(),udid.into());d.insert("apps".into(),compact.into());d.insert("catalog_complete".into(),true.into());
 let mut b=vec![];plist::to_writer_xml(&mut b,&d).map_err(|_|reject("snapshot-serialization","catalog","unavailable"))?;
 if b.len()>65536{return Err(reject("snapshot-size","catalog","unavailable"));}Ok(b)
}
pub async fn preflight(rsd:&RsdHandshake,provider:&mut impl RsdProvider,udid:&str,output:&str)->Result<()> {
 use std::{fs::OpenOptions,io::Write,os::unix::fs::OpenOptionsExt};
 let apps=lookup(rsd,provider).await?;if !apps.is_empty(){validate(&apps)?;std::eprintln!("MIRSA_PREFLIGHT_WARN_V1 reason=identity-policy-relaxed component=main team=unavailable");}
 let b=snapshot_bytes(&apps,udid)?;let mut f=OpenOptions::new().write(true).create_new(true).mode(0o600).open(output)?;f.write_all(&b)?;f.sync_all()?;Ok(())
}
pub async fn install(rsd:&RsdHandshake,provider:&mut impl RsdProvider,udid:&str,ipa:&str,snapshot:&str,handoff:Option<&str>)->Result<()> {
 let m=std::fs::symlink_metadata(snapshot)?;
 if !m.is_file()||m.len()>65536 {return Err(failure("install-preflight","LocalValidationError").into());}
 let expected:plist::Dictionary=plist::from_bytes(&std::fs::read(snapshot)?)?;
 if expected.get("udid").and_then(plist::Value::as_string)!=Some(udid){return Err(reject("device-binding","catalog","unavailable"));}
 let apps=lookup(rsd,provider).await?;let id=select_target(&expected,&apps)?;
 crate::test_install::install_core(rsd,provider,ipa,&id,Some(&apps),Some(snapshot),handoff).await
}
#[cfg(test)]mod tests{
 use super::*;
 fn app()->plist::Dictionary{
  let id="com.alaa.mirsa.S72V3W2Y49";let mut m=plist::Dictionary::new();m.insert("CFBundleIdentifier".into(),id.into());
  let mut ext=plist::Dictionary::new();ext.insert("CFBundleIdentifier".into(),"org.actual.unusual.extension".into());
  let mut plugins=plist::Dictionary::new();plugins.insert("actual".into(),ext.into());m.insert("PlugIns".into(),plugins.into());
  let mut a=plist::Dictionary::new();a.insert(id.into(),m.into());a
 }
 #[test]fn relaxed_metadata_accepts_actual_extension_without_entitlements(){
  let a=app();assert_eq!(validate(&a).unwrap(),"com.alaa.mirsa.S72V3W2Y49");assert_eq!(installed_team(&a).unwrap(),"S72V3W2Y49");
  let mut response=plist::Dictionary::new();response.insert("LookupResult".into(),a.clone().into());
  assert_eq!(crate::install_protocol::catalog_response(&response).unwrap(),a);
 }
 #[test]fn identity_metadata_mismatch_is_warning_not_stop(){
  let mut a=app();let m=a.values_mut().next().unwrap().as_dictionary_mut().unwrap();
  for key in ["TeamIdentifier","GroupContainers","Entitlements"]{m.insert(key.into(),"contradiction".into());}
  assert!(validate(&a).is_ok());let mut state=plist::Dictionary::new();state.insert("selected_team".into(),"Z012345678".into());state.insert("apps".into(),false.into());
  assert_eq!(select_target(&state,&a).unwrap(),"com.alaa.mirsa.S72V3W2Y49");
 }
 #[test]fn valid_entitlement_has_priority_then_suffix_then_account_fallback(){
  let mut a=app();let mut e=plist::Dictionary::new();e.insert("com.apple.developer.team-identifier".into(),"Z012345678".into());
  a.values_mut().next().unwrap().as_dictionary_mut().unwrap().insert("Entitlements".into(),e.into());
  assert_eq!(installed_team(&a).unwrap(),"Z012345678");
  let v=a.remove("com.alaa.mirsa.S72V3W2Y49").unwrap();let mut m=v.as_dictionary().unwrap().clone();m.remove("Entitlements");m.insert("CFBundleIdentifier".into(),BASE.into());a.insert(BASE.into(),m.into());
  assert_eq!(installed_team(&a).unwrap(),"");
 }
 #[test]fn unusable_ambiguous_or_unsafe_identity_still_stops(){
  let mut a=app();let v=a.values().next().unwrap().clone();a.insert(BASE.into(),v);assert!(validate(&a).is_err());
  let mut a=app();a.values_mut().next().unwrap().as_dictionary_mut().unwrap().remove("PlugIns");assert!(validate(&a).is_ok());
  assert!(!safe_bundle("../unsafe/identifier"));assert!(!safe_bundle("line\nidentifier"));
 }
 #[test]fn actual_plugin_dictionary_key_is_identity_fallback_only_when_usable(){
  for value in [None,Some("../unsafe")]{
   let mut a=app();let plugins=a.values_mut().next().unwrap().as_dictionary_mut().unwrap().get_mut("PlugIns").unwrap().as_dictionary_mut().unwrap();
   let mut ext=plugins.remove("actual").unwrap();ext.as_dictionary_mut().unwrap().remove("CFBundleIdentifier");
   if let Some(v)=value{ext.as_dictionary_mut().unwrap().insert("CFBundleIdentifier".into(),v.into());}
   plugins.insert("org.actual.key.identity".into(),ext);assert!(validate(&a).is_ok());
  }
  let mut a=app();let plugins=a.values_mut().next().unwrap().as_dictionary_mut().unwrap().get_mut("PlugIns").unwrap().as_dictionary_mut().unwrap();
  plugins.values_mut().next().unwrap().as_dictionary_mut().unwrap().remove("CFBundleIdentifier");
  assert!(validate(&a).is_ok());
 }
 #[test]fn native_does_not_assume_artifact_plugin_count_or_metadata_presence(){
  let mut a=app();let m=a.values_mut().next().unwrap().as_dictionary_mut().unwrap();
  let mut extra=plist::Dictionary::new();extra.insert("CFBundleIdentifier".into(),"org.actual.second".into());
  m.get_mut("PlugIns").unwrap().as_dictionary_mut().unwrap().insert("second".into(),extra.into());assert!(validate(&a).is_ok());
  a.values_mut().next().unwrap().as_dictionary_mut().unwrap().insert("PlugIns".into(),false.into());assert!(validate(&a).is_ok());
  a.values_mut().next().unwrap().as_dictionary_mut().unwrap().remove("PlugIns");assert!(validate(&a).is_ok());
 }
 #[test]fn redundant_main_identifier_is_warning_only(){
  for value in [None,Some("org.redundant.mismatch")]{
   let mut a=app();let m=a.values_mut().next().unwrap().as_dictionary_mut().unwrap();m.remove("CFBundleIdentifier");
   if let Some(v)=value{m.insert("CFBundleIdentifier".into(),v.into());}
   assert!(validate(&a).is_ok());let mut d=plist::Dictionary::new();d.insert("LookupResult".into(),a.clone().into());assert!(crate::install_protocol::catalog_response(&d).is_ok());
  }
 }
 #[test]fn exact_usable_extension_and_bundle_grammar(){
  for id in ["a","a..b",".a.b","a.b.","a/b.c","a.b\nc"]{assert!(!safe_bundle(id));}
  assert!(safe_bundle("org.actual_extension-1"));
  let mut a=app();a.values_mut().next().unwrap().as_dictionary_mut().unwrap().get_mut("PlugIns").unwrap().as_dictionary_mut().unwrap().clear();assert!(validate(&a).is_ok());
 }
 #[test]fn duplicate_and_unsafe_actual_extension_ids_warn_only(){
  for bad in ["com.alaa.mirsa.S72V3W2Y49","../unsafe"]{
   let mut a=app();let plugins=a.values_mut().next().unwrap().as_dictionary_mut().unwrap().get_mut("PlugIns").unwrap().as_dictionary_mut().unwrap();
   plugins.values_mut().next().unwrap().as_dictionary_mut().unwrap().insert("CFBundleIdentifier".into(),bad.into());assert!(validate(&a).is_ok());
  }
 }
 #[test]fn failure_output_has_fixed_grammar_and_no_metadata(){
  let e=crate::install_protocol::preflight_failure("duplicate-identity","extension","unavailable");let d=e.preflight.unwrap();
  let line=format!("MIRSA_PREFLIGHT_V1 reason={} component={} team={}",d.reason,d.component,d.team);
  assert_eq!(line,"MIRSA_PREFLIGHT_V1 reason=duplicate-identity component=extension team=unavailable");
  assert!(!line.contains("S72V3W2Y49"));assert!(!line.contains("com.alaa"));assert!(!line.contains("/private"));
 }
 #[test]fn fresh_requires_complete_catalog_and_usable_account_team(){
  let a=plist::Dictionary::new();let mut s=plist::Dictionary::new();assert!(select_target(&s,&a).is_err());
  s.insert("catalog_complete".into(),true.into());s.insert("selected_team".into(),"Z012345678".into());assert_eq!(select_target(&s,&a).unwrap(),"com.alaa.mirsa.Z012345678");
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
  // A unique candidate remains installed even without optional metadata.
  assert_eq!(crate::install_protocol::catalog_response(&catalog(&["com.alaa.mirsa.ab12345678"])).unwrap().len(),1);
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

#[cfg(test)]mod wifi18_tests{
 use super::*;
 fn apps()->plist::Dictionary{let mut a=plist::Dictionary::new();a.insert(BASE.into(),plist::Dictionary::new().into());a}
 #[test]fn bulk_metadata_old_overflow_compacts_without_identity_loss(){
  let mut a=apps();let m=a.get_mut(BASE).unwrap().as_dictionary_mut().unwrap();m.insert("IconData".into(),plist::Value::Data(vec![7;100000]));
  let mut e=plist::Dictionary::new();e.insert("application-identifier".into(),"S72V3W2Y49.com.alaa.mirsa".into());e.insert("com.apple.developer.team-identifier".into(),"S72V3W2Y49".into());e.insert("unused".into(),plist::Value::Data(vec![3;100000]));m.insert("Entitlements".into(),e.clone().into());
  let mut ext=plist::Dictionary::new();ext.insert("CFBundleIdentifier".into(),"com.alaa.mirsa.setup.liveactivity".into());ext.insert("Entitlements".into(),e.into());let mut p=plist::Dictionary::new();p.insert("MirsaLiveActivity.appex".into(),ext.into());m.insert("PlugIns".into(),p.into());
  let mut old=vec![];plist::to_writer_xml(&mut old,&a).unwrap();assert!(old.len()>65536);
  let b=snapshot_bytes(&a,"synthetic").unwrap();assert!(b.len()<4096);let d:plist::Dictionary=plist::from_bytes(&b).unwrap();let m=d["apps"].as_dictionary().unwrap()[BASE].as_dictionary().unwrap();assert!(!m.contains_key("IconData"));let e=m["Entitlements"].as_dictionary().unwrap();assert_eq!(e["application-identifier"].as_string(),Some("S72V3W2Y49.com.alaa.mirsa"));assert_eq!(m["PlugIns"].as_dictionary().unwrap()["MirsaLiveActivity.appex"].as_dictionary().unwrap()["Entitlements"],m["Entitlements"]);
 }
 #[test]fn bounded_compact_output_has_exact_safe_failure(){let mut a=apps();let m=a.get_mut(BASE).unwrap().as_dictionary_mut().unwrap();let mut p=plist::Dictionary::new();for i in 0..1000{let mut e=plist::Dictionary::new();e.insert("CFBundleIdentifier".into(),format!("org.synthetic.ext{i}").into());p.insert(format!("ext{i}"),e.into());}m.insert("PlugIns".into(),p.into());let e=snapshot_bytes(&a,"synthetic").unwrap_err();let e=e.downcast_ref::<crate::install_protocol::InstallFailure>().unwrap();assert_eq!(e.preflight.as_ref().unwrap().reason,"snapshot-size");}
 #[test]fn malformed_extension_hints_do_not_reject_main(){for v in [false.into(),"invalid".into(),plist::Dictionary::new().into()]{let mut a=apps();let mut p=plist::Dictionary::new();p.insert("bad".into(),v);a.get_mut(BASE).unwrap().as_dictionary_mut().unwrap().insert("PlugIns".into(),p.into());assert!(validate(&a).is_ok());assert!(snapshot_bytes(&a,"synthetic").is_ok());}}
 #[test]fn unknown_namespace_with_unique_main_warns_not_fresh(){let mut d=plist::Dictionary::new();let mut a=apps();let mut m=plist::Dictionary::new();m.insert("CFBundleIdentifier".into(),"com.alaa.mirsa.liveactivity".into());a.insert("com.alaa.mirsa.liveactivity".into(),m.into());d.insert("LookupResult".into(),a.into());let c=crate::install_protocol::catalog_response(&d).unwrap();assert_eq!(c.len(),1);assert!(c.contains_key(BASE));}
}

#[cfg(test)]mod lookup_reason_tests{
 #[test]fn failed_lookup_cannot_be_fresh_and_keeps_exact_safe_reason(){
  for (class,reason)in [("MalformedResponse","lookup-malformed"),("ResponseLimit","lookup-limit"),("TimeoutError","lookup-timeout"),("OperationError","lookup-failed"),("TransportError","lookup-failed")]{
   let e=super::lookup_failure(crate::install_protocol::failure("install-preflight",class));
   assert_eq!(e.preflight.unwrap().reason,reason);
  }
  let e=super::lookup_failure(crate::install_protocol::preflight_failure("candidate-count","catalog","unavailable"));
  assert_eq!(e.preflight.unwrap().reason,"candidate-count");
 }
 #[test]fn complete_empty_snapshot_is_fresh_but_malformed_and_ambiguous_never_are(){
  let empty=plist::Dictionary::new();let bytes=super::snapshot_bytes(&empty,"synthetic").unwrap();
  let s:plist::Dictionary=plist::from_bytes(&bytes).unwrap();assert_eq!(s["catalog_complete"].as_boolean(),Some(true));assert!(s["apps"].as_dictionary().unwrap().is_empty());
  let mut malformed=plist::Dictionary::new();malformed.insert(super::BASE.into(),false.into());assert!(super::snapshot_bytes(&malformed,"synthetic").is_err());
  let mut ambiguous=plist::Dictionary::new();ambiguous.insert(super::BASE.into(),plist::Dictionary::new().into());ambiguous.insert(format!("{}.A1B2C3D4E5",super::BASE),plist::Dictionary::new().into());assert!(super::snapshot_bytes(&ambiguous,"synthetic").is_err());
 }
 #[test] fn compact_keeps_bounded_identity_groups(){
  let mut e=plist::Dictionary::new();e.insert("keychain-access-groups".into(),plist::Value::Array(vec!["A1B2C3D4E5.*".into()]));
  e.insert("com.apple.security.application-groups".into(),plist::Value::Array(vec!["group.com.alaa.mirsa".into()]));
  e.insert("com.apple.private.secret".into(),"x".into());
  let mut m=plist::Dictionary::new();m.insert("Entitlements".into(),e.into());
  let out=crate::mirsa_update::compact_component(&m);let ent=out["Entitlements"].as_dictionary().unwrap();
  assert_eq!(ent["keychain-access-groups"].as_array().unwrap()[0].as_string(),Some("A1B2C3D4E5.*"));
  assert!(ent.contains_key("com.apple.security.application-groups"));assert!(!ent.contains_key("com.apple.private.secret"));
  let mut bad=plist::Dictionary::new();bad.insert("keychain-access-groups".into(),plist::Value::Array(vec!["ok".into(),1u64.into()]));
  let mut m=plist::Dictionary::new();m.insert("Entitlements".into(),bad.into());
  assert!(!crate::mirsa_update::compact_component(&m)["Entitlements"].as_dictionary().unwrap().contains_key("keychain-access-groups"));
 }
}
