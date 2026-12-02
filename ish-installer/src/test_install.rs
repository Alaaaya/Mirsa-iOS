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
    use idevice::{RsdService, afc::{AfcClient, opcode::AfcFopenMode}, installation_proxy::InstallationProxyClient};
    if !allowed(bundle) { return Err("not the standalone test bundle".into()); }
    let m = std::fs::symlink_metadata(ipa)?;
    if !m.is_file() || m.len()>4*1024*1024 || m.len()<1024 { return Err("invalid test IPA".into()); }
    let checked = std::process::Command::new("python3").args(["-c", r#"import sys,zipfile,plistlib
with zipfile.ZipFile(sys.argv[1]) as z:
 infos=[i for i in z.infolist() if i.filename.startswith('Payload/') and i.filename.count('/')==2 and i.filename.endswith('.app/Info.plist')]
 assert len(infos)==1 and infos[0].file_size<65536
 assert plistlib.loads(z.read(infos[0]))['CFBundleIdentifier']==sys.argv[2]
 assert not any('.appex/' in i.filename for i in z.infolist())
"#, ipa, bundle]).status()?;
    if !checked.success() {return Err("IPA identity mismatch".into());}
    let port = |name: &str| -> Result<u16> {
        let s=rsd.services.get(name).ok_or("missing service")?;
        if s.port==0 || s.uses_remote_xpc {return Err("unsupported service".into());} Ok(s.port)
    };
    let stream=provider.connect_to_service_port(port("com.apple.mobile.installation_proxy.shim.remote")?).await?;
    let mut proxy=<InstallationProxyClient as RsdService>::from_stream(stream).await?;
    let apps=proxy.get_apps(Some("Any"),Some(vec![bundle.into()])).await?;
    if apps.keys().any(|k|k!=bundle) || apps.contains_key(bundle) {return Err("refuse overwrite or unfiltered response".into());}
    let stream=provider.connect_to_service_port(port("com.apple.afc.shim.remote")?).await?;
    let mut afc=<AfcClient as RsdService>::from_stream(stream).await?;
    let name=format!("MirsaSigncheck-{:016x}.ipa",rand::random::<u64>());
    if afc.list_dir("/").await?.iter().any(|n|n==&name) {return Err("staging collision".into());}
    let result: Result<()> = async {
        let bytes=std::fs::read(ipa)?;
        let mut f=afc.open(name.clone(),AfcFopenMode::WrOnly).await?;
        for chunk in bytes.chunks(32*1024) {f.write_entire(chunk).await?;}
        f.close().await?;
        std::println!("عم ثبّت التطبيق التجريبي فقط…");
        proxy.install(name.clone(),None).await?;
        let apps=proxy.get_apps(Some("Any"),Some(vec![bundle.into()])).await?;
        if !apps.contains_key(bundle) || apps.keys().any(|k|k!=bundle) {return Err("install not confirmed".into());}
        std::println!("تم تأكيد تثبيت Mirsa Signcheck Test. مرسى ما تغيّر."); Ok(())
    }.await;
    let cleanup=afc.remove(name).await; result?; cleanup?; Ok(())
}
#[cfg(test)] mod tests {
 #[test] fn isolated_bundle(){assert!(super::allowed("com.alaa.mirsa.signcheck.S72V3W2Y49")); for s in ["com.alaa.mirsa.S72V3W2Y49","app.mirsa.katvoice","com.alaa.mirsa.setup","com.alaa.mirsa.signcheck.../"]{assert!(!super::allowed(s));}}
}
