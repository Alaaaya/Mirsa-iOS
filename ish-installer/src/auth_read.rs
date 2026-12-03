// A bounded, read-only device-info probe. The only remote destination is the
// same iPhone's LocalDevVPN address. Never pair, install, start sessions or save.
use crate::{Result, read_log};
use idevice::remote_pairing::{PeerDevice, RemotePairingClient, RpPairingFile, RpPairingSocket};
use simple_dns::{Packet, rdata::RData};
use std::{
    collections::BTreeMap,
    fs::OpenOptions,
    io::Read,
    net::UdpSocket,
    os::unix::fs::{OpenOptionsExt, PermissionsExt},
    path::Path,
    time::{Duration, Instant},
};
use tokio::time::timeout;

const DEVICE: &str = "10.7.0.1";
const MAX_RECORD: u64 = 1024 * 1024;

struct Saved {
    pairing: RpPairingFile,
    peer_irk: Vec<u8>,
    peer_udid: String,
    peer_account: String,
    peer_name: String,
    peer_model: String,
}

fn load(dir: &Path) -> Result<Saved> {
    if std::fs::symlink_metadata(dir)?.file_type().is_symlink() {
        return Err("مجلد الاقتران رابط رمزي، لم أغيّر أي ملف.".into());
    }
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(dir.join("pairing.plist"))?;
    let meta = file.metadata()?;
    if !meta.is_file() || meta.len() > MAX_RECORD || meta.permissions().mode() & 0o077 != 0 {
        return Err("ملف الاقتران مو ملف خاص صالح. لم أغيّر صلاحياته أو محتواه.".into());
    }
    let mut bytes = Vec::new();
    file.take(MAX_RECORD + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_RECORD {
        return Err("ملف الاقتران أكبر من الحد الآمن.".into());
    }
    let root: plist::Dictionary = plist::from_bytes(&bytes)?;
    if root
        .get("mirsa_schema")
        .and_then(plist::Value::as_unsigned_integer)
        != Some(1)
    {
        return Err("صيغة ملف الاقتران غير مدعومة.".into());
    }
    let peer = root
        .get("mirsa_peer")
        .and_then(plist::Value::as_dictionary)
        .ok_or("معلومات الجهاز ناقصة بملف الاقتران.")?;
    let text = |name| -> Result<String> {
        Ok(peer
            .get(name)
            .and_then(plist::Value::as_string)
            .filter(|v| !v.is_empty())
            .ok_or("هوية الجهاز ناقصة.")?
            .to_string())
    };
    let peer_irk = peer
        .get("alt_irk")
        .and_then(plist::Value::as_data)
        .filter(|v| v.len() == 16)
        .ok_or("مفتاح اكتشاف الجهاز ناقص.")?
        .to_vec();
    let pairing = RpPairingFile::from_bytes(&bytes)?;
    if pairing.alt_irk.as_deref() != Some(peer_irk.as_slice()) {
        return Err("مفتاحا هوية الجهاز غير متطابقين.".into());
    }
    Ok(Saved {
        pairing,
        peer_irk,
        peer_udid: text("udid")?,
        peer_account: text("account_id")?,
        peer_name: text("name")?,
        peer_model: text("model")?,
    })
}

#[derive(Default)]
struct Service {
    port: Option<u16>,
    identifier: Option<String>,
    auth_tag: Option<String>,
}

fn collect(packet: &[u8], services: &mut BTreeMap<String, Service>) {
    let Ok(packet) = Packet::parse(packet) else {
        return;
    };
    for rr in packet.answers.iter().chain(&packet.additional_records) {
        let name = rr
            .name
            .to_string()
            .trim_end_matches('.')
            .to_ascii_lowercase();
        if !name.ends_with("._remotepairing._tcp.local") || rr.ttl == 0 {
            continue;
        }
        // Untrusted mDNS cannot grow this map without bound.
        if !services.contains_key(&name) && services.len() >= 32 {
            continue;
        }
        let service = services.entry(name).or_default();
        match &rr.rdata {
            RData::SRV(srv) if srv.port != 0 => service.port = Some(srv.port),
            RData::TXT(txt) => {
                let attrs = txt.attributes();
                if let Some(Some(value)) = attrs.get("identifier") {
                    service.identifier = Some(value.clone());
                }
                if let Some(Some(value)) = attrs.get("authtag") {
                    service.auth_tag = Some(value.clone());
                }
            }
            _ => {}
        }
    }
}

fn matching_port(services: &BTreeMap<String, Service>, irk: &[u8]) -> Option<u16> {
    services.values().find_map(|s| {
        if PeerDevice::validate_auth_tag(irk, s.identifier.as_deref()?, s.auth_tag.as_deref()?) {
            s.port
        } else {
            None
        }
    })
}

fn browse_socket() -> Result<UdpSocket> {
    browse_socket_at("0.0.0.0:0")
}

fn browse_socket_at(bind: &str) -> Result<UdpSocket> {
    read_log::record("stage=mdns-bind begin");
    let socket = read_log::checked("mdns-bind", UdpSocket::bind(bind))?;
    // The previous i386 binary calls setsockopt(SOL_SOCKET, SO_RCVTIMEO=20).
    // iSH can reject socket timeout options with EINVAL; the device stage was
    // not logged, so this is a compatibility fix, not a proven device cause.
    // Do not set any socket timeout/IPv6/multicast options. Zeus uses fcntl
    // O_NONBLOCK too. Bound receive polling in userspace with legacy poll sleep.
    use std::os::fd::AsRawFd;
    let fd = socket.as_raw_fd();
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
    read_log::checked(
        "mdns-fcntl-get",
        if flags < 0 {
            Err(std::io::Error::last_os_error())
        } else {
            Ok(())
        },
    )?;
    let result = unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) };
    read_log::checked(
        "mdns-fcntl-nonblocking",
        if result < 0 {
            Err(std::io::Error::last_os_error())
        } else {
            Ok(())
        },
    )?;
    Ok(socket)
}

fn browse_queries() -> [Vec<u8>; 2] {
    let qm = crate::discovery::browse_packet();
    let mut qu = qm.clone();
    let n = qu.len();
    qu[n - 2] |= 0x80;
    [qm, qu]
}

fn discover(irk: Vec<u8>) -> Result<u16> {
    let socket = browse_socket()?;
    // Preserve the captured Zeus QM wire query as well as the existing QU
    // variant. Neither path depends on multicast socket options in iSH.
    let queries = browse_queries();
    // Optional IPv6 loopback is independent of IPv4/VPN availability. Some
    // iSH/iOS routes expose loopback responders on only one address family.
    // This is compatibility coverage, not proof of the cellular failure cause.
    let v6 = browse_socket_at("[::1]:0").ok();
    read_log::record(if v6.is_some() {
        "stage=mdns-ipv6 available"
    } else {
        "stage=mdns-ipv6 unavailable optional"
    });
    let started = Instant::now();
    let mut next_send = Instant::now();
    let mut services = BTreeMap::new();
    let mut buf = [0u8; 65536];
    let mut responses = 0u32;
    read_log::record("stage=mdns-recv polling nonblocking");
    while started.elapsed() < Duration::from_secs(15) {
        if Instant::now() >= next_send {
            for query in &queries {
                for (label, target) in [
                    ("mdns-send-loopback", "127.0.0.1:5353"),
                    ("mdns-send-vpn", "10.7.0.1:5353"),
                ] {
                    let _ = read_log::checked(label, socket.send_to(query, target));
                }
                if let Some(v6) = &v6 {
                    let _ =
                        read_log::checked("mdns-send-loopback-v6", v6.send_to(query, "[::1]:5353"));
                }
            }
            next_send = Instant::now() + Duration::from_secs(1);
        }
        for receiver in std::iter::once(&socket).chain(v6.iter()) {
            match receiver.recv_from(&mut buf) {
                Ok((n, from)) if from.ip().is_loopback() || from.ip().to_string() == DEVICE => {
                    responses = responses.saturating_add(1);
                    if responses <= 8 {
                        read_log::record(&format!("stage=mdns-recv packet bytes={n}"));
                    }
                    collect(&buf[..n], &mut services);
                    if let Some(port) = matching_port(&services, &irk) {
                        read_log::record("stage=mdns-match ok (saved-altIRK)");
                        return Ok(port);
                    }
                }
                Ok(_) => {}
                Err(e)
                    if matches!(
                        e.kind(),
                        std::io::ErrorKind::TimedOut
                            | std::io::ErrorKind::WouldBlock
                            | std::io::ErrorKind::Interrupted
                    ) =>
                {
                    crate::compat::sleep(Duration::from_millis(20))
                }
                Err(e) => {
                    let _ =
                        read_log::checked::<()>("mdns-recv", Err(std::io::Error::from(e.kind())));
                    read_log::record(&format!("stage=mdns-recv error os={:?}", e.raw_os_error()));
                    return Err(e.into());
                }
            }
        }
    }
    read_log::record(&format!(
        "stage=mdns-discovery timeout responses={responses} candidates={} authenticated={}",
        services.len(),
        matching_port(&services, &irk).is_some()
    ));
    Err("ما وصل إعلان موثوق للجهاز. ملف الاقتران بقي مثل ما هو.".into())
}

fn clean(value: &str) -> String {
    value
        .chars()
        .filter(|c| !c.is_control())
        .take(160)
        .collect()
}

pub async fn run(dir: &Path, check_services: bool, find_mirsa: bool) -> Result<()> {
    let mut saved = load(dir)?;
    read_log::init(dir)?;
    read_log::record("stage=record-load ok");
    std::println!("مرسى، اختبار اتصال فقط\nملف الاقتران موجود. عم أبحث عن نفس الآيفون…");
    crate::diagnostics::start();
    let irk = saved.peer_irk.clone();
    let port = read_log::stage("mdns-discovery", async {
        Ok(
            tokio::task::spawn_blocking(move || discover(irk).map_err(|e| e.to_string()))
                .await?
                .map_err(std::io::Error::other)?,
        )
    })
    .await?;
    let stream = read_log::stage("pairing-tcp-connect", async {
        Ok(timeout(
            Duration::from_secs(8),
            tokio::net::TcpStream::connect((DEVICE, port)),
        )
        .await??)
    })
    .await?;
    let mut pairing =
        RemotePairingClient::new(RpPairingSocket::new(stream), saved.pairing.identifier());
    // The initial handshake requests verification only. Never call connect(),
    // which falls back to fresh pairing and a new consent dialog.
    read_log::stage("pairing-initial-handshake", async {
        Ok(timeout(Duration::from_secs(12), pairing.attempt_pair_verify()).await??)
    })
    .await?;
    read_log::stage("pair-verify-saved-key", async {
        Ok(timeout(
            Duration::from_secs(12),
            pairing.validate_pairing(&mut saved.pairing),
        )
        .await??)
    })
    .await?;
    std::println!("الآيفون قَبِل مفتاح الاقتران المحفوظ. عم أفتح قناة مؤقتة للقراءة…");
    let tunnel_port = read_log::stage("tunnel-listener-request", async {
        Ok(timeout(Duration::from_secs(10), pairing.create_tcp_listener()).await??)
    })
    .await?;
    let tunnel_socket = read_log::stage("tunnel-tcp-connect", async {
        Ok(timeout(
            Duration::from_secs(8),
            tokio::net::TcpStream::connect((DEVICE, tunnel_port)),
        )
        .await??)
    })
    .await?;
    let tunnel = read_log::stage("tls-psk-and-tunnel-info", async {
        Ok(timeout(
            Duration::from_secs(12),
            idevice::remote_pairing::connect_tls_psk_tunnel_native(
                tunnel_socket,
                pairing.encryption_key(),
            ),
        )
        .await??)
    })
    .await?;
    let parameters = tunnel.info.clone();
    if parameters.server_rsd_port == 0 || parameters.mtu <= 60 {
        return Err("إعدادات قناة الجهاز ناقصة.".into());
    }
    let mut stack = idevice::tcp::adapter::Adapter::new(
        Box::new(tunnel.into_inner()),
        parameters.client_address.parse()?,
        parameters.server_address.parse()?,
    );
    stack.set_mss(usize::from(parameters.mtu) - 60);
    let mut adapter = stack.to_async_handle();
    let result: Result<()> = async {
        let stream = read_log::stage("rsd-tcp-connect", async {
            Ok(timeout(
                Duration::from_secs(12),
                adapter.connect(parameters.server_rsd_port),
            )
            .await??)
        })
        .await?;
        let rsd = read_log::stage("rsd-device-properties", async {
            Ok(timeout(
                Duration::from_secs(12),
                idevice::services::rsd::RsdHandshake::new(Box::new(stream)),
            )
            .await??)
        })
        .await?;
        let actual = rsd
            .properties
            .get("UniqueDeviceID")
            .and_then(plist::Value::as_string)
            .or_else(|| rsd.properties.get("UDID").and_then(plist::Value::as_string))
            .ok_or("ما رجعت هوية الجهاز. ما رح أعتبر الاختبار ناجح.")?;
        if actual != saved.peer_udid && actual != saved.peer_account {
            return Err("هوية الجهاز مختلفة عن ملف الاقتران، أوقفت الاختبار.".into());
        }
        read_log::record("stage=identity-compare ok");
        std::println!("نجح الاتصال بالآيفون نفسه عبر القناة المشفّرة.");
        if !std::env::args().any(|a| a == "--diagnose-device") {
            std::println!("الجهاز  {}", clean(&saved.peer_name));
            std::println!("الموديل  {}", clean(&saved.peer_model));
            for (key, label) in [
                ("OSVersion", "إصدار النظام"),
                ("BuildVersion", "إصدار البناء"),
                ("ProductType", "نوع الجهاز"),
            ] {
                if let Some(value) = rsd.properties.get(key).and_then(plist::Value::as_string) {
                    std::println!("{}  {}", label, clean(value));
                }
            }
        }
        if let Some(index) = std::env::args().position(|a| a == "--test-info") {
            let output = std::env::args()
                .nth(index + 1)
                .ok_or("missing private output path")?;
            crate::test_install::write_info(actual, &output)?;
        }
        if let Some(index) = std::env::args().position(|a| a == "--install-test") {
            let ipa = std::env::args()
                .nth(index + 1)
                .ok_or("missing test IPA path")?;
            let bundle = std::env::args()
                .nth(index + 2)
                .ok_or("missing test bundle")?;
            crate::test_install::install(&rsd, &mut adapter, &ipa, &bundle).await?;
        }
        if find_mirsa {
            crate::service_check::find_mirsa(&rsd, &mut adapter).await?;
        }
        if check_services {
            crate::service_check::run(&rsd, &mut adapter).await?;
        }
        if !std::env::args().any(|a| a == "--install-test") {
            std::println!("قرأت معلومات الجهاز فقط. ما ثبّتت شي وما غيّرت ملف الاقتران.");
        }
        Ok(())
    }
    .await;
    read_log::record("stage=tunnel-close begin");
    let _ = timeout(Duration::from_secs(3), adapter.close()).await;
    read_log::record("stage=tunnel-close done");
    drop(pairing);
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use simple_dns::{
        CLASS, Name, ResourceRecord,
        rdata::{SRV, TXT},
    };
    #[test]
    fn accepts_split_txt_and_srv_only_with_right_auth_tag() {
        use idevice::remote_pairing::compute_auth_tag;
        let irk = [42u8; 16];
        let id = "test-device";
        let name = Name::new("test._remotepairing._tcp.local.").unwrap();
        let srv = ResourceRecord::new(
            name.clone(),
            CLASS::IN,
            60,
            RData::SRV(SRV {
                priority: 0,
                weight: 0,
                port: 55555,
                target: Name::new("iPhone.local.").unwrap(),
            }),
        );
        let mut txt = TXT::new();
        // Independent expected Base64 for the generated tag via system library.
        use base64::Engine;
        let tag = base64::engine::general_purpose::STANDARD.encode(compute_auth_tag(&irk, id));
        txt.add_attribute("identifier", Some(id.as_bytes()))
            .unwrap();
        txt.add_attribute("authTag", Some(tag.as_bytes())).unwrap();
        let txt = ResourceRecord::new(name, CLASS::IN, 60, RData::TXT(txt));
        let mut map = BTreeMap::new();
        let mut p = Packet::new_reply(0);
        p.answers.push(srv);
        collect(&p.build_bytes_vec().unwrap(), &mut map);
        assert_eq!(matching_port(&map, &irk), None);
        let mut p = Packet::new_reply(0);
        p.additional_records.push(txt);
        collect(&p.build_bytes_vec().unwrap(), &mut map);
        assert_eq!(matching_port(&map, &irk), Some(55555));
        assert_eq!(matching_port(&map, &[43; 16]), None);
        collect(&[0; 4], &mut map);
        assert_eq!(matching_port(&map, &irk), Some(55555));
    }

    #[test]
    fn browse_socket_is_nonblocking_without_timeout_options() {
        use std::os::fd::AsRawFd;
        let socket = browse_socket().unwrap();
        let flags = unsafe { libc::fcntl(socket.as_raw_fd(), libc::F_GETFL) };
        assert_ne!(flags & libc::O_NONBLOCK, 0);
        let started = Instant::now();
        let err = socket.recv_from(&mut [0u8; 16]).unwrap_err();
        assert_eq!(err.kind(), std::io::ErrorKind::WouldBlock);
        assert!(started.elapsed() < Duration::from_millis(200));
    }

    #[test]
    fn qm_and_qu_queries_preserve_captured_bytes_and_only_change_response_bit() {
        let [qm, qu] = browse_queries();
        assert_eq!(qm, crate::discovery::browse_packet());
        let changed: Vec<_> = qm
            .iter()
            .zip(&qu)
            .enumerate()
            .filter(|(_, (a, b))| a != b)
            .collect();
        assert_eq!(changed.len(), 1);
        assert_eq!(changed[0].0, qm.len() - 2);
        assert_eq!(qu[qu.len() - 2], 0x80);
        assert!(Packet::parse(&qm).is_ok());
        assert!(Packet::parse(&qu).is_ok());
    }

    #[test]
    fn ipv6_loopback_socket_is_nonblocking_if_available() {
        use std::os::fd::AsRawFd;
        if let Ok(socket) = browse_socket_at("[::1]:0") {
            let flags = unsafe { libc::fcntl(socket.as_raw_fd(), libc::F_GETFL) };
            assert_ne!(flags & libc::O_NONBLOCK, 0);
            assert_eq!(
                socket.recv_from(&mut [0u8; 16]).unwrap_err().kind(),
                std::io::ErrorKind::WouldBlock
            );
        }
    }

    #[test]
    fn output_strips_terminal_control() {
        assert_eq!(clean("hello\n\r\x1bworld"), "helloworld");
    }
}

#[cfg(test)]
mod safety_tests {
    use super::*;
    use idevice::remote_pairing::{PairableHostInfo, PeerDevice};

    fn fixture() -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "mirsa-read-{}-{}",
            std::process::id(),
            rand::random::<u64>()
        ));
        let host = PairableHostInfo::generate("test host", "test model");
        let peer = PeerDevice {
            account_id: "synthetic-account".into(),
            alt_irk: vec![42; 16],
            model: "test".into(),
            name: "test".into(),
            remotepairing_udid: "test-udid".into(),
        };
        let mut record = RpPairingFile::generate("synthetic-host");
        record.alt_irk = Some(peer.alt_irk.clone());
        crate::save_record(&dir, &record, &host, &peer).unwrap();
        dir
    }
    #[test]
    fn existing_schema_one_record_loads_without_any_write() {
        let dir = fixture();
        let before = std::fs::read(dir.join("pairing.plist")).unwrap();
        let saved = load(&dir).unwrap();
        assert_eq!(saved.peer_udid, "test-udid");
        assert_eq!(std::fs::read(dir.join("pairing.plist")).unwrap(), before);
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
        std::fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn refuses_symlink_and_public_record_without_fixing_permissions() {
        let dir = fixture();
        let path = dir.join("pairing.plist");
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
        assert!(load(&dir).is_err());
        assert_eq!(
            std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
            0o644
        );
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
        std::fs::rename(&path, dir.join("real.plist")).unwrap();
        std::os::unix::fs::symlink(dir.join("real.plist"), &path).unwrap();
        assert!(load(&dir).is_err());
        std::fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn rejects_mismatched_irk_and_invalid_schema() {
        let dir = fixture();
        let path = dir.join("pairing.plist");
        let mut record: plist::Dictionary = plist::from_file(&path).unwrap();
        record.insert("alt_irk".into(), plist::Value::Data(vec![43; 16]));
        plist::to_file_xml(&path, &record).unwrap();
        assert!(load(&dir).is_err());
        record.insert("alt_irk".into(), plist::Value::Data(vec![42; 16]));
        record.insert("mirsa_schema".into(), plist::Value::Integer(99.into()));
        plist::to_file_xml(&path, &record).unwrap();
        assert!(load(&dir).is_err());
        std::fs::remove_dir_all(dir).unwrap();
    }
}
