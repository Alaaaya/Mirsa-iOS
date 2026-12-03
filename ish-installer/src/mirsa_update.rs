use crate::{Result,install_protocol::{step,failure}};
use idevice::{provider::RsdProvider,services::rsd::RsdHandshake};
pub const TEAM:&str="U4Q689E4A3";
pub const IDS:[&str;3]=["com.alaa.mirsa","com.alaa.mirsa.S72V3W2Y49","com.alaa.mirsa.U4Q689E4A3"];
pub fn validate(apps:&plist::Dictionary)->Result<String>{
 if apps.len()!=1{return Err(failure("install-preflight","IsolationError").into());}
 let(id,v)=apps.iter().next().ok_or("missing app")?;if !IDS.contains(&id.as_str()){return Err(failure("install-preflight","IsolationError").into());}
 fn component(v:&plist::Value,id:&str)->bool{
  let Some(m)=v.as_dictionary()else{return false};let Some(e)=m.get("Entitlements").and_then(plist::Value::as_dictionary)else{return false};
  if m.get("CFBundleIdentifier").and_then(plist::Value::as_string)!=Some(id) || e.get("com.apple.developer.team-identifier").and_then(plist::Value::as_string)!=Some(TEAM) || e.get("application-identifier").and_then(plist::Value::as_string)!=Some(format!("{TEAM}.{id}").as_str()) || e.get("get-task-allow").and_then(plist::Value::as_boolean).is_none() {return false;}
  if m.get("TeamIdentifier").is_some_and(|t|t.as_string()!=Some(TEAM)){return false;}
  let Some(g)=e.get("com.apple.security.application-groups").and_then(plist::Value::as_array)else{return false};
  if g.len()!=1 || !g[0].as_string().is_some_and(|s|s.starts_with("group.com.alaa.mirsa")){return false;}
  let Some(c)=m.get("GroupContainers").and_then(plist::Value::as_dictionary)else{return false};
  if c.len()!=1 || c.keys().next().map(|k|k.as_str())!=g[0].as_string() || !c.values().all(|s|s.as_string().is_some_and(|s|!s.is_empty())) {return false;}
  e.get("keychain-access-groups").and_then(plist::Value::as_array).is_some_and(|a|!a.is_empty() && a.iter().all(|s|s.as_string().is_some_and(|s|s.starts_with(&format!("{TEAM}.")))))
 }
 if !component(v,id){return Err(failure("install-preflight","IsolationError").into());}
 let plugins=v.as_dictionary().and_then(|m|m.get("PlugIns")).and_then(plist::Value::as_dictionary).ok_or_else(||failure("install-preflight","IsolationError"))?;
 if plugins.len()!=1 || !plugins.values().all(|v|component(v,&format!("{id}.liveactivity"))){return Err(failure("install-preflight","IsolationError").into());}
 let child=plugins.values().next().and_then(plist::Value::as_dictionary).and_then(|v|v.get("Entitlements")).and_then(plist::Value::as_dictionary).and_then(|e|e.get("com.apple.security.application-groups"));
 let parent=v.as_dictionary().and_then(|v|v.get("Entitlements")).and_then(plist::Value::as_dictionary).and_then(|e|e.get("com.apple.security.application-groups"));
 if child!=parent{return Err(failure("install-preflight","IsolationError").into());}Ok(id.clone())
}
pub async fn lookup(rsd:&RsdHandshake,provider:&mut impl RsdProvider)->Result<plist::Dictionary>{
 use idevice::{RsdService,installation_proxy::InstallationProxyClient};
 let service=rsd.services.get("com.apple.mobile.installation_proxy.shim.remote").ok_or_else(||failure("install-service","MissingService"))?;
 if service.port==0 || service.uses_remote_xpc{return Err(failure("install-service","UnsupportedService").into());}
 let stream=step("install-proxy-connect",provider.connect_to_service_port(service.port)).await?;
 let mut p=step("install-proxy-checkin",<InstallationProxyClient as RsdService>::from_stream(stream)).await?;
 let s=idevice::IdeviceService::get_socket(&mut p).ok_or_else(||failure("install-preflight","TransportError"))?;
 Ok(crate::install_protocol::lookup(s.as_mut(),&IDS.iter().map(|s|s.to_string()).collect::<Vec<_>>()).await?)
}
pub async fn preflight(rsd:&RsdHandshake,provider:&mut impl RsdProvider,udid:&str,output:&str)->Result<()> {
 use std::{fs::OpenOptions,io::Write,os::unix::fs::OpenOptionsExt};
 let apps=lookup(rsd,provider).await?;
 let mut d=plist::Dictionary::new();d.insert("udid".into(),udid.into());d.insert("apps".into(),apps.into());
 let mut b=vec![];plist::to_writer_xml(&mut b,&d)?;let mut f=OpenOptions::new().write(true).create_new(true).mode(0o600).open(output)?;f.write_all(&b)?;f.sync_all()?;Ok(())
}
pub async fn install(rsd:&RsdHandshake,provider:&mut impl RsdProvider,udid:&str,ipa:&str,snapshot:&str)->Result<()> {
 let m=std::fs::symlink_metadata(snapshot)?;
 if !m.is_file()||m.len()>65536 {return Err(failure("install-preflight","LocalValidationError").into());}
 let expected:plist::Dictionary=plist::from_bytes(&std::fs::read(snapshot)?)?;
 if expected.get("udid").and_then(plist::Value::as_string)!=Some(udid){return Err(failure("install-preflight","IsolationError").into());}
 let apps=lookup(rsd,provider).await?;let id=validate(&apps)?;
 if expected.get("apps").and_then(plist::Value::as_dictionary)!=Some(&apps){return Err(failure("install-preflight","IsolationError").into());}
 crate::test_install::install_core(rsd,provider,ipa,&id,Some(&apps),Some(snapshot)).await
}
#[cfg(test)]mod tests{#[test]fn missing_ambiguous_and_wrong_team_stop(){for xml in ["<dict/>","<dict><key>com.alaa.mirsa</key><dict/></dict>","<dict><key>com.alaa.mirsa</key><dict/><key>com.alaa.mirsa.S72V3W2Y49</key><dict/></dict>"]{let d:plist::Dictionary=plist::from_bytes(format!("<?xml version=\"1.0\"?><plist version=\"1.0\">{xml}</plist>").as_bytes()).unwrap();assert!(super::validate(&d).is_err());}}}
#[cfg(test)] mod identity_tests {
 use super::*;
 fn component(id:&str)->plist::Value {
  let group="group.com.alaa.mirsa";
  let mut e=plist::Dictionary::new();e.insert("application-identifier".into(),format!("{TEAM}.{id}").into());e.insert("com.apple.developer.team-identifier".into(),TEAM.into());e.insert("get-task-allow".into(),true.into());e.insert("keychain-access-groups".into(),plist::Value::Array(vec![format!("{TEAM}.{id}").into()]));e.insert("com.apple.security.application-groups".into(),plist::Value::Array(vec![group.into()]));
  let mut containers=plist::Dictionary::new();containers.insert(group.into(),"/private/synthetic-container".into());
  let mut c=plist::Dictionary::new();c.insert("CFBundleIdentifier".into(),id.into());c.insert("Entitlements".into(),e.into());c.insert("GroupContainers".into(),containers.into());c.into()
 }
 fn app(id:&str)->plist::Dictionary {let mut c=component(id);let mut p=plist::Dictionary::new();p.insert("plugin".into(),component(&format!("{id}.liveactivity")));c.as_dictionary_mut().unwrap().insert("PlugIns".into(),p.into());let mut a=plist::Dictionary::new();a.insert(id.into(),c);a}
 #[test]fn positive_each_candidate_no_suffix_inference(){for id in IDS {assert_eq!(validate(&app(id)).unwrap(),id);}}
 #[test]fn missing_wrong_or_ambiguous_identity_stops(){let id=IDS[0];for key in ["Entitlements","GroupContainers","PlugIns"]{let mut a=app(id);a.get_mut(id).unwrap().as_dictionary_mut().unwrap().remove(key);assert!(validate(&a).is_err());}let mut a=app(id);a.insert(IDS[1].into(),component(IDS[1]));assert!(validate(&a).is_err());}
 #[test]fn wrong_team_or_keychain_stops(){let id=IDS[0];for key in ["com.apple.developer.team-identifier","keychain-access-groups"]{let mut a=app(id);let e=a.get_mut(id).unwrap().as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();e.insert(key.into(),"S72V3W2Y49".into());assert!(validate(&a).is_err());}}
}
