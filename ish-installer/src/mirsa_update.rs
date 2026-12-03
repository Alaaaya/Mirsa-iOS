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
 let mut ids=std::collections::HashSet::new();ids.insert(id.as_str());
 for (key,v) in plugins{
  let m=v.as_dictionary().ok_or_else(||reject("metadata-dictionary","extension","unavailable"))?;
  let ext=m.get("CFBundleIdentifier").and_then(plist::Value::as_string).filter(|s|safe_bundle(s)).or_else(||safe_bundle(key).then_some(key.as_str())).ok_or_else(||reject("bundle-identifier","extension","unavailable"))?;
  if !ids.insert(ext){return Err(reject("duplicate-identity","extension","unavailable"));}
 }
 Ok(id.clone())
}
pub fn select_target(expected:&plist::Dictionary,apps:&plist::Dictionary)->Result<String>{
 if !apps.is_empty(){return validate(apps);}
 if expected.get("catalog_complete").and_then(plist::Value::as_boolean)!=Some(true){return Err(reject("catalog-incomplete","catalog","unavailable"));}
 let selected=expected.get("selected_team").and_then(plist::Value::as_string).filter(|s|team_valid(s)).ok_or_else(||reject("selected-team","catalog","invalid"))?;
 Ok(format!("{BASE}.{selected}"))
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
 let apps=lookup(rsd,provider).await?;if !apps.is_empty(){validate(&apps)?;std::eprintln!("MIRSA_PREFLIGHT_WARN_V1 reason=identity-policy-relaxed component=main team=unavailable");}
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
  assert!(validate(&a).is_err());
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
 #[test]fn duplicate_and_unsafe_actual_extension_ids_stop(){
  for bad in ["com.alaa.mirsa.S72V3W2Y49","../unsafe"]{
   let mut a=app();let plugins=a.values_mut().next().unwrap().as_dictionary_mut().unwrap().get_mut("PlugIns").unwrap().as_dictionary_mut().unwrap();
   plugins.values_mut().next().unwrap().as_dictionary_mut().unwrap().insert("CFBundleIdentifier".into(),bad.into());assert!(validate(&a).is_err());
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
