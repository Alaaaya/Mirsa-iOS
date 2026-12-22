#!/usr/bin/env python3
"""Compile the exact production retry + profile/fallback control flow with device boundary doubles.
No physical-device/network claim. Existing identity and Swift tests remain independent.
"""
from pathlib import Path
import os, subprocess, tempfile
root=Path(__file__).resolve().parents[1]
s=(root/'rust-core/src/sideload.rs').read_text()
retry=s.split('async fn connect_self_renew_tunnel67(',1)[1].split('\nasync fn install(',1)[0]
retry='async fn connect_self_renew_tunnel67('+retry
install=s.split('async fn install(',1)[1].split('\nasync fn uninstall(',1)[0]
branch=install.split('if install_intent == "selfRenew54" {',2)[2].split('\n    // .66 evidence',1)[0]
branch='if install_intent == "selfRenew54" {'+branch
assert 'let mut tunnel = match install_intent.as_str()' in install
assert install.index('self_renew_profiles') > install.index('preflight_self_renew')
assert branch.index('self_renew_profiles') < branch.index('tokio::time::timeout')
assert branch.index('drop(tunnel)') < branch.index('connect_self_renew_tunnel67') < branch.index('preflight_self_renew')
assert 'install_app' not in branch and '.remove(' not in branch
assert install.index('preflight_self_renew',install.index('self_renew_profiles')) < install.index('install_app_rsd_mode')
assert 'install_app_mode(provider, &signed, cb, return_when_accepted)' in install
# The post-signing tunnel cannot be reused while an old relay is still alive.
postsign=install.split('drop(guard);',1)[1].split('// Prefer profile-only renewal',1)[0]
assert postsign.index('drop(tunnel)') < postsign.index('connect_self_renew_tunnel67') < postsign.index('preflight_self_renew')
harness=r'''
use std::cell::RefCell;
#[derive(Default)] struct State { connects:usize, fail_connects:usize, live:usize, profile_mode:u8, bad_profile:bool, bad_identity:bool, installs:usize, checks:usize, cancelled:usize }
thread_local! { static STATE:RefCell<State>=RefCell::new(State::default()); }
fn state<T>(f:impl FnOnce(&mut State)->T)->T { STATE.with(|s| f(&mut s.borrow_mut())) }
struct Logger;
impl Logger { fn log(&self,_:impl AsRef<str>){} }
struct AppDeviceTunnel;
impl Drop for AppDeviceTunnel { fn drop(&mut self){ state(|s|s.live-=1); } }
fn tunnel()->AppDeviceTunnel { state(|s|{assert_eq!(s.live,0,"overlapping relays");s.live+=1;}); AppDeviceTunnel }
mod exploit { use super::*; pub async fn connect_tunnel(_: &[u8],_:&Logger)->Result<AppDeviceTunnel,String>{
 let fail=state(|s|{ s.connects+=1;s.connects<=s.fail_connects });
 if fail {Err("connect timeout :49152".into())}else{Ok(tunnel())}
} }
struct Cancel;
impl Drop for Cancel {fn drop(&mut self){state(|s|s.cancelled+=1);}}
async fn install_profiles_on_tunnel(_: &mut AppDeviceTunnel,_:&[&[u8]])->Result<(),String>{
 let _cancel=Cancel;
 match state(|s|s.profile_mode){0=>Ok(()),1=>Err("misagent unavailable".into()),_=>std::future::pending().await}
}
mod personal_sign { pub mod install_identity { use super::super::*;
 pub fn self_renew_profiles(_: &(),_: &String)->Result<Vec<Vec<u8>>,String>{
 if state(|s|s.bad_profile){Err("unauthorized profile".into())}else{Ok(vec![vec![1]])}}
 pub async fn preflight_self_renew(_: &(),_: &mut AppDeviceTunnel,_:&Logger)->Result<(),String>{
 state(|s|s.checks+=1); if state(|s|s.bad_identity){Err("identity mismatch".into())}else{Ok(())}}
} }
struct Team {team_id:String}
struct Info;
impl Info {fn get(&self,_:&str)->Option<&Self>{Some(self)} fn as_string(&self)->Option<&str>{Some("2.9.15")}}
fn progress(_:f64,_:&str){}
'''
body=r'''
async fn renew()->Result<serde_json::Value,String>{
 let install_intent="selfRenew54";let signed=();let team=Team{team_id:"TEAM".into()};
 let mut tunnel=tunnel();let info=Info;let bundle_id="com.alaa.mirsa.TEAM";let expires=42;
 let pairing=vec![];let logger=&Logger;
'''+branch+r'''
 state(|s|s.installs+=1);
 Ok(serde_json::json!({"profile_only":false}))
}
#[tokio::test(start_paused=true)]async fn profile_success_never_reinstalls(){
 let v=renew().await.unwrap();assert_eq!(v["profile_only"],true);
 state(|s|{assert_eq!(s.installs,0);assert_eq!(s.connects,0);assert_eq!(s.live,0);});}
#[tokio::test(start_paused=true)]async fn service_error_reconnects_rechecks_and_falls_back(){
 state(|s|s.profile_mode=1);assert_eq!(renew().await.unwrap()["profile_only"],false);
 state(|s|{assert_eq!(s.installs,1);assert_eq!(s.connects,1);assert_eq!(s.checks,1);assert_eq!(s.live,0);});}
#[tokio::test(start_paused=true)]async fn timeout_cancels_service_before_full_fallback(){
 state(|s|s.profile_mode=2);assert_eq!(renew().await.unwrap()["profile_only"],false);
 state(|s|{assert_eq!(s.cancelled,1);assert_eq!(s.installs,1);assert_eq!(s.checks,1);assert_eq!(s.live,0);});}
#[tokio::test(start_paused=true)]async fn bad_profiles_never_fall_back(){
 state(|s|s.bad_profile=true);assert!(renew().await.unwrap_err().contains("unauthorized"));
 state(|s|{assert_eq!(s.installs,0);assert_eq!(s.connects,0);});}
#[tokio::test(start_paused=true)]async fn changed_identity_on_reconnect_never_installs(){
 state(|s|{s.profile_mode=1;s.bad_identity=true;});assert!(renew().await.unwrap_err().contains("identity mismatch"));
 state(|s|{assert_eq!(s.installs,0);assert_eq!(s.checks,1);});}
#[tokio::test(start_paused=true)]async fn failed_reconnect_is_not_success(){
 state(|s|{s.profile_mode=1;s.fail_connects=2;});assert!(renew().await.unwrap_err().contains("49152"));
 state(|s|{assert_eq!(s.installs,0);assert_eq!(s.connects,2);assert_eq!(s.live,0);});}
#[tokio::test(start_paused=true)]async fn initial_connection_retries_once(){
 state(|s|s.fail_connects=1);let t=connect_self_renew_tunnel67(&[],&Logger).await.unwrap();drop(t);
 state(|s|{assert_eq!(s.connects,2);assert_eq!(s.live,0);});}
'''
with tempfile.TemporaryDirectory(prefix='mirsa67-control-') as d:
 p=Path(d);(p/'src').mkdir();(p/'src/lib.rs').write_text(harness+retry+body)
 (p/'Cargo.toml').write_text('[package]\nname="mirsa67_control_test"\nversion="0.1.0"\nedition="2021"\n[dependencies]\ntokio={version="1",features=["macros","rt","time","test-util"]}\nserde_json="1"\n')
 subprocess.run([os.environ.get('CARGO','cargo'),'test','--manifest-path',str(p/'Cargo.toml'),'--quiet'],check=True)
print('PASS exact production self-renew67 control flow, 7 cases; no device proof')
