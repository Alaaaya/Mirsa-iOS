//! Read-only service reachability, never an installation readiness guarantee.
use crate::{Result, read_log};
use idevice::{
    RsdService,
    afc::AfcClient,
    installation_proxy::InstallationProxyClient,
    provider::RsdProvider,
    services::rsd::{RsdHandshake, RsdService as Advertisement},
};
use std::time::Duration;
use tokio::time::timeout;
const AFC: &str = "com.apple.afc.shim.remote";
const INSTALL: &str = "com.apple.mobile.installation_proxy.shim.remote";
const BUNDLE: &str = "com.alaa.mirsa";

fn advertised(rsd: &RsdHandshake, name: &str) -> Option<u16> {
    rsd.services.get(name).and_then(usable)
}
fn usable(s: &Advertisement) -> Option<u16> {
    // These two vendored clients implement RSDCheckin, not remote XPC.
    (s.port != 0 && !s.uses_remote_xpc).then_some(s.port)
}
async fn afc(provider: &mut impl RsdProvider, port: u16) -> Result<()> {
    let stream = provider.connect_to_service_port(port).await?;
    let mut client = <AfcClient as RsdService>::from_stream(stream).await?;
    // Raw API is essential on i386: typed DeviceInfo uses usize for storage
    // and fails on normal iPhones with capacities above 4GiB. No names dumped.
    let info = client.get_device_info_raw().await?;
    for key in ["FSTotalBytes", "FSFreeBytes"] {
        info.get(key)
            .and_then(|s| s.parse::<u64>().ok())
            .ok_or("invalid AFC device info")?;
    }
    drop(info);
    let entries = client.list_dir("/").await?;
    if entries.len() > 4096 {
        return Err("root entry count exceeds diagnostic limit".into());
    }
    // Neither names nor counts are written to logs or stdout.
    Ok(())
}
async fn lookup(provider: &mut impl RsdProvider, port: u16) -> Result<bool> {
    let stream = provider.connect_to_service_port(port).await?;
    let mut client = <InstallationProxyClient as RsdService>::from_stream(stream).await?;
    let result = client
        .get_apps(Some("Any"), Some(vec![BUNDLE.to_string()]))
        .await?;
    if result.keys().any(|k| k != BUNDLE) {
        return Err("server ignored bundle filter".into());
    }
    Ok(result.contains_key(BUNDLE))
}
async fn discovery(provider: &mut impl RsdProvider, port: u16) -> Result<Vec<(String, String)>> {
    let stream = provider.connect_to_service_port(port).await?;
    let mut client = <InstallationProxyClient as RsdService>::from_stream(stream).await?;
    #[cfg(feature="readonly")]
    { Ok(client.find_mirsa_user_apps().await?) }
    #[cfg(not(feature="readonly"))]
    { let _ = client; Err("discovery disabled in install-only binary".into()) }
}
pub async fn find_mirsa(rsd: &RsdHandshake, provider: &mut impl RsdProvider) -> Result<()> {
    std::println!("البحث عن معرّفات مرسى بين تطبيقات المستخدم، قراءة فقط");
    let port = advertised(rsd, INSTALL).ok_or("User lookup service unavailable")?;
    let matches = read_log::stage("installation-proxy-user-mirsa-discovery", async {
        Ok(timeout(Duration::from_secs(30), discovery(provider, port)).await??)
    })
    .await?;
    if matches.is_empty() {
        std::println!("ما لقيت معرّف تطبيق فيه mirsa ضمن تطبيقات المستخدم.");
    }
    for (id, name) in matches {
        std::println!("{}  {}", id, name);
    }
    std::println!("عرضت النتائج المطابقة فقط. ما حفظت قائمة التطبيقات وما غيّرت شي.");
    Ok(())
}
pub async fn run(rsd: &RsdHandshake, provider: &mut impl RsdProvider) -> Result<()> {
    std::println!("فحص خدمات التثبيت، قراءة فقط");
    let mut complete = true;
    if let Some(port) = advertised(rsd, AFC) {
        std::println!("خدمة الملفات موجودة. عم جرّب قراءتها…");
        match read_log::stage("afc-read-only", async {
            Ok(timeout(Duration::from_secs(15), afc(provider, port)).await??)
        })
        .await
        {
            Ok(()) => std::println!("نجحت قراءة معلومات خدمة الملفات ومجلدها الرئيسي."),
            Err(_) => {
                complete = false;
                std::println!("خدمة الملفات موجودة، بس ما اكتمل اختبار قراءتها.");
            }
        }
    } else {
        complete = false;
        read_log::record("stage=afc-advertisement unavailable-or-unsupported");
        std::println!("خدمة الملفات مو معلنة بصيغة مدعومة ضمن هالقناة.");
    }
    if let Some(port) = advertised(rsd, INSTALL) {
        std::println!("خدمة إدارة التطبيقات موجودة. عم اسأل عن مرسى فقط…");
        match read_log::stage("installation-proxy-lookup-mirsa-only", async {
            Ok(timeout(Duration::from_secs(15), lookup(provider, port)).await??)
        })
        .await
        {
            Ok(true) => std::println!("نجحت القراءة، مرسى موجود على الآيفون."),
            Ok(false) => std::println!("نجحت القراءة، ما لقيت معرّف مرسى المطلوب."),
            Err(_) => {
                complete = false;
                std::println!("خدمة إدارة التطبيقات موجودة، بس ما اكتمل الاستعلام.");
            }
        }
    } else {
        complete = false;
        read_log::record("stage=installation-advertisement unavailable-or-unsupported");
        std::println!("خدمة إدارة التطبيقات مو معلنة بصيغة مدعومة ضمن هالقناة.");
    }
    std::println!("ما رفعت أو ثبّتت أو حذفت أي شي. نجاح القراءة ما بيضمن صلاحية التوقيع أو التثبيت.");
    if complete {
        Ok(())
    } else {
        Err("read-only service check incomplete".into())
    }
}

#[cfg(all(test, feature="readonly"))]
mod tests {
    use super::*;
    use idevice::{
        Idevice, IdeviceError, ReadWrite,
        afc::{
            opcode::AfcOpcode,
            packet::{AfcPacket, AfcPacketHeader},
        },
    };
    use tokio::io::{AsyncReadExt, AsyncWriteExt, DuplexStream};
    fn value(v: serde_json::Value) -> plist::Value {
        plist::to_value(&v).unwrap()
    }
    #[derive(Debug)]
    struct Provider(Option<DuplexStream>);
    impl RsdProvider for Provider {
        async fn connect_to_service_port(
            &mut self,
            _: u16,
        ) -> std::result::Result<Box<dyn ReadWrite>, IdeviceError> {
            Ok(Box::new(self.0.take().unwrap()))
        }
    }
    async fn receive(s: &mut DuplexStream) -> plist::Value {
        let len = s.read_u32().await.unwrap();
        assert!(len < 1024 * 1024);
        let mut b = vec![0; len as usize];
        s.read_exact(&mut b).await.unwrap();
        plist::from_bytes(&b).unwrap()
    }
    async fn reply(s: &mut DuplexStream, v: plist::Value) {
        let mut b = Vec::new();
        v.to_writer_binary(&mut b).unwrap();
        s.write_u32(b.len() as u32).await.unwrap();
        s.write_all(&b).await.unwrap();
    }
    async fn checkin(s: &mut DuplexStream) {
        let req = receive(s).await;
        assert_eq!(
            req.as_dictionary()
                .unwrap()
                .get("Request")
                .unwrap()
                .as_string(),
            Some("RSDCheckin")
        );
        reply(s, value(serde_json::json!({"Request":"RSDCheckin"}))).await;
        reply(s, value(serde_json::json!({"Request":"StartService"}))).await;
    }
    async fn afc_packet(s: &mut DuplexStream, op: u64, body: &[u8]) {
        let mut b = Vec::new();
        for v in [idevice::afc::MAGIC, 40 + body.len() as u64, 40, 0, op] {
            b.extend_from_slice(&v.to_le_bytes());
        }
        b.extend_from_slice(body);
        s.write_all(&b).await.unwrap();
    }
    #[tokio::test]
    async fn afc_wire_contains_only_checkin_device_info_and_root_listing() {
        let (a, mut b) = tokio::io::duplex(4096);
        let server = tokio::spawn(async move {
            checkin(&mut b).await;
            for (op, body) in [
                (
                    11u64,
                    b"FSTotalBytes\x00256000000000\x00FSFreeBytes\x00128000000000\x00".as_slice(),
                ),
                (3u64, b".\0..\0private-root-entry\0".as_slice()),
            ] {
                let mut h = [0u8; 40];
                b.read_exact(&mut h).await.unwrap();
                assert_eq!(u64::from_le_bytes(h[32..40].try_into().unwrap()), op);
                let len = u64::from_le_bytes(h[8..16].try_into().unwrap()) as usize;
                let mut extra = vec![0; len - 40];
                b.read_exact(&mut extra).await.unwrap();
                assert_eq!(
                    extra,
                    if op == 3 {
                        b"/".as_slice()
                    } else {
                        b"".as_slice()
                    }
                );
                afc_packet(&mut b, 2, body).await;
            }
            let mut last = [0u8; 1];
            assert_eq!(b.read(&mut last).await.unwrap(), 0);
        });
        afc(&mut Provider(Some(a)), 1234).await.unwrap();
        server.await.unwrap();
    }
    async fn lookup_case(extras: bool) -> Result<bool> {
        let (a, mut b) = tokio::io::duplex(4096);
        let server = tokio::spawn(async move {
            checkin(&mut b).await;
            let request = receive(&mut b).await;
            idevice::readonly_probe::plist_request(&request).unwrap();
            assert_eq!(
                request
                    .as_dictionary()
                    .unwrap()
                    .get("Command")
                    .unwrap()
                    .as_string(),
                Some("Lookup")
            );
            let result = if extras {
                value(serde_json::json!({"LookupResult":{"com.private.other":{}}}))
            } else {
                value(
                    serde_json::json!({"LookupResult":{"com.alaa.mirsa":{"CFBundleVersion":"synthetic"}}}),
                )
            };
            reply(&mut b, result).await;
            let mut last = [0u8; 1];
            assert_eq!(b.read(&mut last).await.unwrap(), 0);
        });
        let result = lookup(&mut Provider(Some(a)), 1235).await;
        server.await.unwrap();
        result
    }
    #[tokio::test]
    async fn lookup_requests_only_mirsa_and_rejects_inventory() {
        assert!(lookup_case(false).await.unwrap());
        assert!(lookup_case(true).await.is_err());
    }
    #[test]
    fn policy_blocks_mutations_broad_lookup_and_nonroot_reads() {
        for command in [
            "Install",
            "Upgrade",
            "Uninstall",
            "Browse",
            "Archive",
            "Restore",
        ] {
            assert!(
                idevice::readonly_probe::plist_request(&value(
                    serde_json::json!({"Command":command,"ClientOptions":{}})
                ))
                .is_err()
            );
        }
        for ids in [
            None,
            Some(vec!["com.private.other".to_string()]),
            Some(vec![]),
        ] {
            assert!(idevice::readonly_probe::plist_request(&value(serde_json::json!({"Command":"Lookup","ClientOptions":{"ApplicationType":"Any","BundleIDs": ids}}))).is_err());
        }
        for op in [
            AfcOpcode::MakeDir,
            AfcOpcode::Write,
            AfcOpcode::RemovePath,
            AfcOpcode::RemovePathAndContents,
            AfcOpcode::RenamePath,
            AfcOpcode::FileOpen,
            AfcOpcode::GetFileInfo,
            AfcOpcode::ReadDir,
        ] {
            let p = AfcPacket {
                header: AfcPacketHeader {
                    magic: idevice::afc::MAGIC,
                    entire_len: 48,
                    header_payload_len: 48,
                    packet_num: 0,
                    operation: op,
                },
                header_payload: b"/private".to_vec(),
                payload: vec![],
            };
            assert!(idevice::readonly_probe::afc_request(&p).is_err());
        }
    }
    #[test]
    fn rejects_zero_xpc_and_malformed_or_oversize_lengths() {
        let mut s = Advertisement {
            port: 0,
            uses_remote_xpc: false,
            entitlement: String::new(),
            features: None,
            service_version: None,
        };
        assert_eq!(usable(&s), None);
        s.port = 100;
        assert_eq!(usable(&s), Some(100));
        s.uses_remote_xpc = true;
        assert_eq!(usable(&s), None);
        for (entire, header) in [(0, 0), (39, 39), (41, 42), (u64::MAX, 40), (1048577, 40)] {
            assert!(idevice::readonly_probe::afc_lengths(entire, header).is_err());
        }
        assert!(idevice::readonly_probe::afc_lengths(1048576, 40).is_ok());
    }
    #[tokio::test]
    async fn malicious_plist_size_rejected_before_allocation() {
        let (a, mut b) = tokio::io::duplex(4096);
        let task = tokio::spawn(async move {
            let _ = receive(&mut b).await;
            b.write_u32(u32::MAX).await.unwrap();
        });
        assert!(
            <InstallationProxyClient as RsdService>::from_stream(Box::new(a))
                .await
                .is_err()
        );
        task.await.unwrap();
    }
    #[tokio::test]
    async fn malicious_afc_header_rejected_before_underflow() {
        let (a, mut b) = tokio::io::duplex(4096);
        let task = tokio::spawn(async move {
            let mut h = Vec::new();
            for v in [idevice::afc::MAGIC, 0, 0, 0, 2] {
                h.extend_from_slice(&v.to_le_bytes());
            }
            b.write_all(&h).await.unwrap();
        });
        let mut client = AfcClient::new(Idevice::new(Box::new(a), ""));
        assert!(client.read().await.is_err());
        task.await.unwrap();
    }
    async fn discovery_case(response: plist::Value) -> Result<Vec<(String, String)>> {
        let (a, mut b) = tokio::io::duplex(4096);
        let server = tokio::spawn(async move {
            checkin(&mut b).await;
            let req = receive(&mut b).await;
            assert!(idevice::readonly_probe::plist_request(&req).is_err());
            idevice::readonly_probe::plist_request_scoped(&req, true).unwrap();
            assert_eq!(
                req,
                value(
                    serde_json::json!({"Command":"Lookup","ClientOptions":{"ApplicationType":"User"}})
                )
            );
            reply(&mut b, response).await;
            let mut last = [0u8; 1];
            assert_eq!(b.read(&mut last).await.unwrap(), 0);
        });
        let mut client = <InstallationProxyClient as RsdService>::from_stream(Box::new(a)).await?;
        assert!(client.get_apps(Some("User"), None).await.is_err());
        let result = client.find_mirsa_user_apps().await;
        // Capability is always revoked after the one request, including errors.
        assert!(client.get_apps(Some("User"), None).await.is_err());
        drop(client);
        server.await.unwrap();
        Ok(result?)
    }
    #[tokio::test]
    async fn discovery_filters_ids_case_insensitively_not_names_and_sanitizes_matches() {
        let result = discovery_case(value(serde_json::json!({"LookupResult":{
            "com.private.unrelated":{"CFBundleDisplayName":"mirsa should not match"},
            "com.alaa.mirsa.TEAM":{"CFBundleDisplayName":"Mirsa\n\u{001b}\u{202e}","ApplicationType":"User"},
            "COM.ALAA.MIRSA2":{"CFBundleName":"مرسى"},
            "com.system.mirsa":{"CFBundleName":"System","ApplicationType":"System"}
        }}))).await.unwrap();
        assert_eq!(
            result,
            vec![
                ("COM.ALAA.MIRSA2".into(), "مرسى".into()),
                ("com.alaa.mirsa.TEAM".into(), "Mirsa".into())
            ]
        );
    }
    #[tokio::test]
    async fn discovery_empty_malformed_and_private_unrelated_metadata_handled_without_dump() {
        assert!(
            discovery_case(value(serde_json::json!({"LookupResult":{}})))
                .await
                .unwrap()
                .is_empty()
        );
        assert!(
            discovery_case(value(
                serde_json::json!({"LookupResult":{"com.private.other":"private ignored metadata"}})
            ))
            .await
            .unwrap()
            .is_empty()
        );
        assert!(
            discovery_case(value(
                serde_json::json!({"LookupResult":{"com.alaa.mirsa":"malformed"}})
            ))
            .await
            .is_err()
        );
        assert!(
            discovery_case(value(serde_json::json!({"Error":"SyntheticError"})))
                .await
                .is_err()
        );
    }
    #[tokio::test]
    async fn discovery_caps_matches_and_rejects_terminal_bundle_injection() {
        let mut apps = serde_json::Map::new();
        for i in 0..129 {
            apps.insert(format!("com.mirsa.{}", i), serde_json::json!({}));
        }
        assert!(
            discovery_case(value(serde_json::json!({"LookupResult":apps})))
                .await
                .is_err()
        );
        assert!(
            discovery_case(value(
                serde_json::json!({"LookupResult":{"com.mirsa.\n":{"CFBundleName":"x"}}})
            ))
            .await
            .is_err()
        );
    }
    #[test]
    fn discovery_policy_stays_narrow_and_per_connection_with_bounded_frames() {
        for kind in ["Any", "System", "user", ""] {
            assert!(idevice::readonly_probe::plist_request_scoped(&value(serde_json::json!({"Command":"Lookup","ClientOptions":{"ApplicationType":kind}})),true).is_err());
        }
        for command in [
            "Install",
            "Upgrade",
            "Uninstall",
            "Browse",
            "Archive",
            "Restore",
        ] {
            assert!(idevice::readonly_probe::plist_request_scoped(&value(serde_json::json!({"Command":command,"ClientOptions":{"ApplicationType":"User"}})),true).is_err());
        }
        assert!(idevice::readonly_probe::plist_request_scoped(&value(serde_json::json!({"Command":"Lookup","ClientOptions":{"ApplicationType":"User","BundleIDs":["com.other"]}})),true).is_err());
        assert!(idevice::readonly_probe::plist_length(1024 * 1024 + 1, false).is_err());
        assert!(idevice::readonly_probe::plist_length(16 * 1024 * 1024, true).is_ok());
        assert!(idevice::readonly_probe::plist_length(16 * 1024 * 1024 + 1, true).is_err());
        assert!(idevice::readonly_probe::plist_length(u64::MAX, true).is_err());
    }
    #[tokio::test]
    async fn discovery_oversize_frame_rejected_before_allocation_and_policy_reset() {
        let (a, mut b) = tokio::io::duplex(4096);
        let server = tokio::spawn(async move {
            checkin(&mut b).await;
            let _ = receive(&mut b).await;
            b.write_u32(16 * 1024 * 1024 + 1).await.unwrap();
        });
        let mut client = <InstallationProxyClient as RsdService>::from_stream(Box::new(a))
            .await
            .unwrap();
        assert!(client.find_mirsa_user_apps().await.is_err());
        assert!(client.get_apps(Some("User"), None).await.is_err());
        server.await.unwrap();
    }
    #[tokio::test]
    async fn unavailable_services_do_not_connect() {
        let rsd = RsdHandshake {
            services: Default::default(),
            protocol_version: 1,
            properties: Default::default(),
            uuid: String::new(),
        };
        let mut p = Provider(None);
        assert!(run(&rsd, &mut p).await.is_err());
    }
}
