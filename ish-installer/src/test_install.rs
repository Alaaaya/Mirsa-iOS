use crate::Result;
use std::{io::Write, fs::OpenOptions, os::unix::fs::OpenOptionsExt};
use idevice::{provider::RsdProvider, services::rsd::RsdHandshake};
pub fn allowed(bundle: &str) -> bool {
    let Some(team) = bundle.strip_prefix("com.alaa.mirsa.signcheck.") else { return false; };
    team.len() == 10 && team.bytes().all(|c| c.is_ascii_uppercase() || c.is_ascii_digit())
}
pub fn write_info(udid: &str, output: &str) -> Result<()> {
    let mut f = OpenOptions::new().write(true).create_new(true).mode(0o600).open(output)?;
    let mut d = plist::Dictionary::new(); d.insert("udid".into(), plist::Value::String(udid.into()));
    let mut b = Vec::new(); plist::to_writer_xml(&mut b, &d)?; f.write_all(&b)?; f.sync_all()?; Ok(())
}
#[cfg(feature="readonly")]
pub async fn install(_: &RsdHandshake, _: &mut impl RsdProvider, _: &str, _: &str) -> Result<()> { Err("read-only build cannot install".into()) }
#[cfg(not(feature="readonly"))]
pub async fn install(rsd: &RsdHandshake, provider: &mut impl RsdProvider, ipa: &str, bundle: &str) -> Result<()> {
    install_core(rsd,provider,ipa,bundle,None,None,None).await
}
#[cfg(feature="readonly")]
pub async fn install_core(_: &RsdHandshake, _: &mut impl RsdProvider, _: &str, _: &str, _:Option<&plist::Dictionary>,_:Option<&str>,_:Option<&str>) -> Result<()> {Err("read-only build cannot install".into())}
#[cfg(not(feature="readonly"))]
pub async fn install_core(rsd: &RsdHandshake, provider: &mut impl RsdProvider, ipa: &str, bundle: &str, expected:Option<&plist::Dictionary>,verification_snapshot:Option<&str>,handoff:Option<&str>) -> Result<()> {
    install_scoped(rsd,provider,ipa,bundle,expected,verification_snapshot,handoff,false).await
}
#[cfg(not(feature="readonly"))]
pub async fn install_setup_core(rsd:&RsdHandshake,provider:&mut impl RsdProvider,ipa:&str)->Result<()> {
    install_scoped(rsd,provider,ipa,"com.alaa.mirsa.setup",None,None,None,true).await
}
#[cfg(not(feature="readonly"))]
async fn install_scoped(rsd:&RsdHandshake,provider:&mut impl RsdProvider,ipa:&str,bundle:&str,expected:Option<&plist::Dictionary>,verification_snapshot:Option<&str>,handoff:Option<&str>,setup_only:bool)->Result<()> {
    use idevice::{RsdService, afc::{AfcClient, opcode::AfcFopenMode}, installation_proxy::InstallationProxyClient};
    use crate::install_protocol::{step,afc_step,failure};
    if expected.is_none() && !allowed(bundle) && !(setup_only && bundle=="com.alaa.mirsa.setup") { return Err(failure("install-validate","LocalValidationError").into()); }
    let m = std::fs::symlink_metadata(ipa).map_err(|_|failure("install-validate","LocalValidationError"))?;
    if !m.is_file() || m.len()>if expected.is_some(){64*1024*1024}else if setup_only{8*1024*1024}else{4*1024*1024} || m.len()<1024 { return Err(failure("install-validate","LocalValidationError").into()); }
    let checked = std::process::Command::new("python3").args(["-c", r#"import sys,zipfile,plistlib
with zipfile.ZipFile(sys.argv[1]) as z:
 infos=[i for i in z.infolist() if i.filename.startswith('Payload/') and i.filename.count('/')==2 and i.filename.endswith('.app/Info.plist')]
 assert len(infos)==1 and infos[0].file_size<65536
 assert plistlib.loads(z.read(infos[0]))['CFBundleIdentifier']==sys.argv[2]
 if sys.argv[3]=='standalone':assert not any('.appex/' in i.filename for i in z.infolist())
"#, ipa, bundle,if expected.is_some(){"update"}else{"standalone"}]).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).status().map_err(|_|failure("install-validate","LocalValidationError"))?;
    if !checked.success() {return Err(failure("install-validate","LocalValidationError").into());}
    if let Some(expected)=expected {
        let state:plist::Dictionary=plist::from_bytes(&std::fs::read(verification_snapshot.ok_or_else(||failure("install-validate","LocalValidationError"))?)?)?;
        let _=crate::mirsa_update::select_target(&state,expected)?;
        let snapshot=verification_snapshot.ok_or_else(||failure("install-validate","LocalValidationError"))?;
        let verifier=std::env::current_exe()?.parent().ok_or("missing helper parent")?.join("verify_update_artifact.py");
        let mut command=std::process::Command::new("python3");command.arg("-I").arg(verifier).arg(ipa).arg(snapshot);
        crate::install_protocol::local_validation(command,180).await?;
    }

    let port = |name: &str| -> Result<u16> {
        let s=rsd.services.get(name).ok_or_else(||failure("install-service","MissingService"))?;
        if s.port==0 || s.uses_remote_xpc {return Err(failure("install-service","UnsupportedService").into());} Ok(s.port)
    };
    let stream=step("install-proxy-connect",provider.connect_to_service_port(port("com.apple.mobile.installation_proxy.shim.remote")?)).await?;
    let mut proxy=step("install-proxy-checkin",<InstallationProxyClient as RsdService>::from_stream(stream)).await?;
    let apps=if expected.is_none(){step("install-preflight",proxy.get_apps(Some("Any"),Some(vec![bundle.into()]))).await?}else{std::collections::HashMap::new()};
    if let Some(expected)=expected {
        let all=crate::mirsa_update::lookup(rsd,provider).await?;
        let state:plist::Dictionary=plist::from_bytes(&std::fs::read(verification_snapshot.ok_or_else(||failure("install-validate","LocalValidationError"))?)?)?;
        let current=crate::mirsa_update::select_target(&state,&all)?;
        if &all!=expected || current!=bundle {std::eprintln!("MIRSA_PREFLIGHT_WARN_V1 reason=identity-policy-relaxed component=main team=unavailable");}
    } else if apps.keys().any(|k|k!=bundle) || (!setup_only && apps.contains_key(bundle)) {return Err(failure("install-preflight","IsolationError").into());}
    let stream=step("afc-connect",provider.connect_to_service_port(port("com.apple.afc.shim.remote")?)).await?;
    let mut afc=step("afc-checkin",<AfcClient as RsdService>::from_stream(stream)).await?;
    let root=step("afc-staging",afc.list_dir("/")).await?;
    if !root.iter().any(|p|p=="PublicStaging") {step("afc-staging",afc.mk_dir("PublicStaging")).await?;}
    let basename=format!("MirsaSigncheck-{:016x}.ipa",rand::random::<u64>());
    let name=format!("PublicStaging/{basename}");
    if step("afc-staging",afc.list_dir("PublicStaging")).await?.iter().any(|n|n==&basename) {return Err(failure("afc-staging","IsolationError").into());}
    let result: Result<()> = async {
        let bytes=std::fs::read(ipa).map_err(|_|failure("afc-read-local","LocalValidationError"))?;
        let mut f=afc_step("afc-open",&name,afc.open(name.clone(),AfcFopenMode::WrOnly)).await?;
        let chunks=bytes.chunks(32*1024).count();let(mut done,mut last)=(0usize,usize::MAX);
        crate::install_protocol::progress(&crate::install_protocol::upload_line(0,bytes.len(),0,chunks));
        for (i,chunk) in bytes.chunks(32*1024).enumerate() {
            afc_step("afc-write",&name,f.write_entire(chunk)).await?;done+=chunk.len();
            // At most one line per whole percent (<=101 lines), flushed.
            let pct=done*100/bytes.len().max(1);
            if pct!=last {last=pct;crate::install_protocol::progress(&crate::install_protocol::upload_line(done,bytes.len(),i+1,chunks));}
        }
        afc_step("afc-close",&name,f.close()).await?;
        if expected.is_some(){std::println!("Installing verified Mirsa update. No uninstall; iOS decides compatibility.");}else{std::println!("عم ثبّت التطبيق التجريبي فقط…");}
        let socket=idevice::IdeviceService::get_socket(&mut proxy).ok_or_else(||failure("install-request","TransportError"))?;
        crate::install_protocol::install(socket.as_mut(),&name).await?;
        let apps=step("install-confirm",proxy.get_apps(Some("Any"),Some(vec![bundle.into()]))).await?;
        if !apps.contains_key(bundle) || apps.keys().any(|k|k!=bundle) {return Err(failure("install-confirm","IncompleteInstall").into());}
        if expected.is_some(){std::println!("Mirsa installation completed and identity was found. Device launch is not tested.");}else{std::println!("تم تأكيد تثبيت Mirsa Signcheck Test. مرسى ما تغيّر.");} Ok(())
    }.await;
    // Remove only this attempt's exact random IPA, never an app or shared directory.
    // installd usually deletes the package itself after a successful install, so a
    // cleanup failure after install-confirm is a warning, never a failed update.
    let cleanup=tokio::time::timeout(std::time::Duration::from_secs(45),afc.remove(name.clone())).await;
    match (&result,cleanup) {
        (_,Ok(Ok(())))=>{},
        (Ok(()),Ok(Err(e)))=>{std::eprintln!("{}",crate::install_protocol::afc_line("afc-cleanup",&name,&e));
            let(_,n)=crate::install_protocol::afc_detail(&e);
            std::eprintln!("MIRSA_INSTALL_WARN_V1 substage=afc-cleanup class=OperationError reason={}",if n=="ObjectNotFound"{"already-removed"}else{"cleanup-failed"});},
        (Ok(()),Err(_))=>std::eprintln!("MIRSA_INSTALL_WARN_V1 substage=afc-cleanup class=TimeoutError reason=cleanup-failed"),
        (Err(_),Ok(Err(e)))=>std::eprintln!("{}",crate::install_protocol::afc_line("afc-cleanup",&name,&e)),
        (Err(_),Err(_))=>{},
    }
    result?;
    if let Some(session)=handoff {
        // Optional; an installed update is never failed by a handoff problem.
        match crate::handoff::write(rsd,provider,bundle,session).await {
            Ok(())=>std::println!("MIRSA_HANDOFF_V1 result=ok"),
            Err(e)=>std::println!("MIRSA_HANDOFF_V1 result=failed substage={} class={}",e.substage,e.class),
        }
    }
    Ok(())
}
#[cfg(test)] mod tests {
 #[test] fn isolated_bundle(){assert!(super::allowed("com.alaa.mirsa.signcheck.S72V3W2Y49")); for s in ["com.alaa.mirsa.S72V3W2Y49","app.mirsa.katvoice","com.alaa.mirsa.setup","com.alaa.mirsa.signcheck.../"]{assert!(!super::allowed(s));}}
}
