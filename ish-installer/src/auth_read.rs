// A bounded, read-only device-info probe. The only remote destination is the
// same iPhone's pinned VPN address. Target-owned loopbacks are TCP-only probes.
// Never widen legacy peer trust, pair, install, start sessions or save.
use crate::{Result, read_log};
use idevice::remote_pairing::{PeerDevice, RemotePairingClient, RpPairingFile, RpPairingSocket};
use simple_dns::{Packet, rdata::RData};
use std::{
    collections::BTreeMap,
    fs::OpenOptions,
    io::Read,
    net::{IpAddr, SocketAddr, UdpSocket},
    os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt},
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
    let dm = std::fs::symlink_metadata(dir)?;
    if !dm.is_dir() || dm.permissions().mode() & 0o077 != 0 || dm.uid() != unsafe {libc::getuid()} {
        return Err("مجلد الاقتران رابط رمزي، لم أغيّر أي ملف.".into());
    }
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(dir.join("pairing.plist"))?;
    let meta = file.metadata()?;
    if !meta.is_file() || meta.nlink() != 1 || meta.uid() != unsafe {libc::getuid()} || meta.len() > MAX_RECORD || meta.permissions().mode() & 0o077 != 0 {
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
        .is_none_or(|v| v != 1 && v != 2)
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
    if root.get("mirsa_schema").and_then(plist::Value::as_unsigned_integer) == Some(2)
        && (pairing.peer_public_key.is_none() || pairing.peer_identifier.as_deref() != Some(text("account_id")?.as_str())) {
        return Err("ملف الاقتران الآمن ناقص، لازم إعادة اقتران صريحة.".into());
    }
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

// mDNS is untrusted routing metadata, not peer authentication. Never resolve
// arbitrary SRV targets or send pairing material outside the pinned VPN route.
#[derive(Default)]
struct Service {
    srv: Option<(u16, String, Instant)>,
    txt: Option<(String, String, Instant)>,
}
#[derive(Default)]
struct Discovery {
    services: BTreeMap<(IpAddr, String), Service>,
    addresses: BTreeMap<(IpAddr, String), Vec<(IpAddr, Instant)>>,
}
fn dns_name(name: &simple_dns::Name<'_>) -> String {
    name.to_string().trim_end_matches('.').to_ascii_lowercase()
}
fn allowed_ip(ip: IpAddr) -> bool {
    ip == DEVICE.parse::<IpAddr>().unwrap()
        || ip == "127.0.0.1".parse::<IpAddr>().unwrap()
        || ip == "::1".parse::<IpAddr>().unwrap()
}
fn collect(packet: &[u8], source: IpAddr, cache: &mut Discovery, now: Instant) {
    if !allowed_ip(source) {
        return;
    }
    let Ok(packet) = Packet::parse(packet) else {
        return;
    };
    if !packet.has_flags(simple_dns::PacketFlag::RESPONSE) {
        return;
    }
    for rr in packet
        .answers
        .iter()
        .chain(&packet.additional_records)
        .filter(|rr| matches!(rr.rdata, RData::SRV(_)))
        .chain(
            packet
                .answers
                .iter()
                .chain(&packet.additional_records)
                .filter(|rr| matches!(rr.rdata, RData::TXT(_))),
        )
    {
        let name = dns_name(&rr.name);
        let key = (source, name.clone());
        let expiry = now + Duration::from_secs(u64::from(rr.ttl.min(15)));
        if name.ends_with("._remotepairing._tcp.local") {
            if !cache.services.contains_key(&key) && cache.services.len() >= 32 {
                continue;
            }
            let service = cache.services.entry(key).or_default();
            match &rr.rdata {
                RData::SRV(srv) => {
                    let target = dns_name(&srv.target);
                    let next = (srv.port, target, expiry);
                    // A new target/port cannot inherit an earlier TXT identity.
                    if service
                        .srv
                        .as_ref()
                        .is_some_and(|old| old.0 != next.0 || old.1 != next.1)
                    {
                        service.txt = None;
                    }
                    service.srv = (rr.ttl != 0 && srv.port != 0 && next.1.ends_with(".local"))
                        .then_some(next);
                    if service.srv.is_none() {
                        service.txt = None;
                    }
                }
                RData::TXT(txt) => {
                    let attrs = txt.attributes();
                    // Replace the entire TXT, never combine old identifier/new tag.
                    service.txt = if rr.ttl == 0 {
                        None
                    } else {
                        attrs
                            .get("identifier")
                            .and_then(|x| x.as_ref())
                            .zip(attrs.get("authtag").and_then(|x| x.as_ref()))
                            .map(|(id, tag)| (id.clone(), tag.clone(), expiry))
                    };
                }
                _ => {}
            }
        }
    }
    // Address ownership is the exact SRV target and same datagram source.
    // Only exact loopbacks and the pinned VPN IP can ever become candidates.
    for rr in packet.answers.iter().chain(&packet.additional_records) {
        let name = dns_name(&rr.name);
        if !name.ends_with(".local") {
            continue;
        }
        let ip = match &rr.rdata {
            RData::A(a) => IpAddr::V4(a.address.into()),
            RData::AAAA(a) => IpAddr::V6(a.address.into()),
            _ => continue,
        };
        let key = (source, name);
        if !cache.addresses.contains_key(&key) && cache.addresses.len() >= 64 {
            continue;
        }
        let entries = cache.addresses.entry(key).or_default();
        entries.retain(|(old, until)| *old != ip && *until > now);
        if rr.ttl != 0 && allowed_ip(ip) && entries.len() < 3 {
            entries.push((ip, now + Duration::from_secs(u64::from(rr.ttl.min(15)))));
        }
    }
}
fn matching_endpoints(
    cache: &Discovery,
    irk: &[u8],
    own_id: &str,
    now: Instant,
) -> Vec<SocketAddr> {
    let mut endpoints = Vec::new();
    for ((source, _), s) in &cache.services {
        let (Some((port, target, srv_until)), Some((id, tag, txt_until))) = (&s.srv, &s.txt) else {
            continue;
        };
        if *srv_until <= now
            || *txt_until <= now
            || id.eq_ignore_ascii_case(own_id)
            || !PeerDevice::validate_auth_tag(irk, id, tag)
        {
            continue;
        }
        // Preserve the historically pinned route first. Local loopback TCP-only
        // fallbacks require a target-owned address, not merely a local sender.
        let vpn = SocketAddr::new(DEVICE.parse().unwrap(), *port);
        if !endpoints.contains(&vpn) {
            endpoints.push(vpn);
        }
        if let Some(addresses) = cache.addresses.get(&(*source, target.clone())) {
            for (ip, until) in addresses {
                if *until > now && source.is_loopback() && ip.is_loopback() {
                    let addr = SocketAddr::new(*ip, *port);
                    if !endpoints.contains(&addr) {
                        endpoints.push(addr);
                    }
                }
            }
        }
    }
    endpoints.sort_by_key(|a| (a.ip().to_string() != DEVICE, *a));
    endpoints.truncate(8);
    endpoints
}

async fn connect_candidates(
    endpoints: &[SocketAddr],
) -> Result<(tokio::net::TcpStream, SocketAddr)> {
    let mut last = None;
    for endpoint in endpoints {
        read_log::record(&format!(
            "stage=pairing-endpoint attempt endpoint={endpoint}"
        ));
        let result = read_log::stage("pairing-tcp-connect", async {
            Ok(timeout(
                Duration::from_secs(3),
                tokio::net::TcpStream::connect(endpoint),
            )
            .await??)
        })
        .await;
        match result {
            Ok(stream) => {
                read_log::record(&format!(
                    "stage=pairing-endpoint connected endpoint={endpoint}"
                ));
                return Ok((stream, *endpoint));
            }
            Err(e) => last = Some(e),
        }
    }
    Err(last.unwrap_or_else(|| "no authenticated discovery endpoint".into()))
}
fn require_pinned_peer(endpoint: SocketAddr, pairing: &RpPairingFile) -> Result<()> {
    let ip = endpoint.ip();
    if ![DEVICE.parse::<IpAddr>()?, "127.0.0.1".parse()?, "::1".parse()?].contains(&ip)
        || pairing.peer_public_key.is_none() || pairing.peer_identifier.is_none() {
        read_log::record("stage=peer-trust blocked re-pair-required no-pairing-bytes-sent");
        return Err("ملف الاقتران القديم ما فيه مفتاح تحقق للآيفون. لازم إعادة اقتران آمنة، بدون Apple ID.".into());
    }
    Ok(())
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

fn discover(irk: Vec<u8>, own_id: String) -> Result<Vec<SocketAddr>> {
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
    let mut services = Discovery::default();
    let mut matched_at = None;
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
                    collect(&buf[..n], from.ip(), &mut services, Instant::now());
                    if !matching_endpoints(&services, &irk, &own_id, Instant::now()).is_empty() {
                        if matched_at.is_none() {
                            read_log::record("stage=mdns-match ok (saved-altIRK)");
                            read_log::record(&format!("stage=mdns-source endpoint={from}"));
                            matched_at = Some(Instant::now());
                        }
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
        if matched_at.is_some_and(|at: Instant| at.elapsed() >= Duration::from_millis(200)) {
            let endpoints = matching_endpoints(&services, &irk, &own_id, Instant::now());
            if !endpoints.is_empty() {
                for endpoint in &endpoints {
                    read_log::record(&format!("stage=mdns-endpoint candidate={endpoint}"));
                }
                return Ok(endpoints);
            }
            matched_at = None;
        }
    }
    read_log::record(&format!(
        "stage=mdns-discovery timeout responses={responses} candidates={} authenticated={}",
        services.services.len(),
        !matching_endpoints(&services, &irk, &own_id, Instant::now()).is_empty()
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
    let own_id = saved.pairing.identifier().to_string();
    let endpoints = read_log::stage("mdns-discovery", async {
        Ok(
            tokio::task::spawn_blocking(move || discover(irk, own_id).map_err(|e| e.to_string()))
                .await?
                .map_err(std::io::Error::other)?,
        )
    })
    .await?;
    let (stream, endpoint) = connect_candidates(&endpoints).await?;
    // Legacy records lack peer signature verification. A loopback listener
    // responding to TCP is NOT proof that it is the saved iPhone.
    require_pinned_peer(endpoint, &saved.pairing)?;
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
    read_log::record(&format!(
        "stage=tunnel-endpoint selected={}",
        SocketAddr::new(endpoint.ip(), tunnel_port)
    ));
    let tunnel_socket = read_log::stage("tunnel-tcp-connect", async {
        Ok(timeout(
            Duration::from_secs(8),
            tokio::net::TcpStream::connect(SocketAddr::new(endpoint.ip(), tunnel_port)),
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
    const INSTANCE: &str = "fixture._remotepairing._tcp.local.";
    fn ip(x: &str) -> IpAddr {
        x.parse().unwrap()
    }
    fn srv(port: u16, target: &str, ttl: u32) -> ResourceRecord<'static> {
        ResourceRecord::new(
            Name::new(INSTANCE).unwrap(),
            CLASS::IN,
            ttl,
            RData::SRV(SRV {
                priority: 0,
                weight: 0,
                port,
                target: Name::new(target).unwrap().into_owned(),
            }),
        )
    }
    fn txt(id: &str, valid: bool, ttl: u32) -> ResourceRecord<'static> {
        use base64::Engine;
        let mut t = TXT::new();
        let irk = if valid { [42; 16] } else { [43; 16] };
        let tag = base64::engine::general_purpose::STANDARD
            .encode(idevice::remote_pairing::compute_auth_tag(&irk, id));
        t.add_attribute("identifier", Some(id.as_bytes())).unwrap();
        t.add_attribute("authTag", Some(tag.as_bytes())).unwrap();
        ResourceRecord::new(
            Name::new(INSTANCE).unwrap(),
            CLASS::IN,
            ttl,
            RData::TXT(t.into_owned()),
        )
    }
    fn addr(host: &str, value: &str, ttl: u32) -> ResourceRecord<'static> {
        let data = match ip(value) {
            IpAddr::V4(a) => RData::A(simple_dns::rdata::A { address: a.into() }),
            IpAddr::V6(a) => RData::AAAA(simple_dns::rdata::AAAA { address: a.into() }),
        };
        ResourceRecord::new(Name::new(host).unwrap().into_owned(), CLASS::IN, ttl, data)
    }
    fn add(c: &mut Discovery, source: &str, records: Vec<ResourceRecord<'static>>, now: Instant) {
        let mut p = Packet::new_reply(0);
        p.answers = records;
        collect(&p.build_bytes_vec().unwrap(), ip(source), c, now);
    }
    fn endpoints(c: &Discovery, now: Instant) -> Vec<SocketAddr> {
        matching_endpoints(c, &[42; 16], "own-advertiser", now)
    }
    #[test]
    fn split_records_require_same_source_exact_auth_and_never_leak_identifiers() {
        let now = Instant::now();
        let mut c = Discovery::default();
        add(
            &mut c,
            "127.0.0.1",
            vec![srv(54321, "phone.local.", 60)],
            now,
        );
        add(&mut c, "::1", vec![txt("saved-peer", true, 60)], now);
        assert!(endpoints(&c, now).is_empty());
        add(&mut c, "127.0.0.1", vec![txt("saved-peer", false, 60)], now);
        assert!(endpoints(&c, now).is_empty());
        add(&mut c, "127.0.0.1", vec![txt("saved-peer", true, 60)], now);
        assert_eq!(endpoints(&c, now), vec!["10.7.0.1:54321".parse().unwrap()]);
    }
    #[test]
    fn srv_target_owned_addresses_only_and_vpn_first() {
        let now = Instant::now();
        let mut c = Discovery::default();
        add(
            &mut c,
            "::1",
            vec![
                srv(54321, "phone.local.", 60),
                txt("saved-peer", true, 60),
                addr("other.local.", "127.0.0.1", 60),
                addr("phone.local.", "::1", 60),
                addr("phone.local.", "192.168.1.1", 60),
                addr("phone.local.", "169.254.169.254", 60),
            ],
            now,
        );
        assert_eq!(
            endpoints(&c, now),
            vec![
                "10.7.0.1:54321".parse().unwrap(),
                "[::1]:54321".parse().unwrap()
            ]
        );
    }
    #[test]
    fn changed_srv_cannot_reuse_old_txt_and_same_packet_order_is_irrelevant() {
        let now = Instant::now();
        let mut c = Discovery::default();
        add(
            &mut c,
            "127.0.0.1",
            vec![srv(54321, "phone.local.", 60), txt("saved-peer", true, 60)],
            now,
        );
        add(&mut c, "127.0.0.1", vec![srv(54322, "new.local.", 60)], now);
        assert!(endpoints(&c, now).is_empty());
        add(
            &mut c,
            "127.0.0.1",
            vec![txt("saved-peer", true, 60), srv(54323, "newer.local.", 60)],
            now,
        );
        assert_eq!(endpoints(&c, now), vec!["10.7.0.1:54323".parse().unwrap()]);
    }
    #[test]
    fn expired_records_and_goodbyes_never_select_stale_ports() {
        let now = Instant::now();
        let mut c = Discovery::default();
        add(
            &mut c,
            "127.0.0.1",
            vec![srv(54321, "phone.local.", 1), txt("saved-peer", true, 60)],
            now,
        );
        assert!(endpoints(&c, now + Duration::from_secs(2)).is_empty());
        add(
            &mut c,
            "127.0.0.1",
            vec![srv(54321, "phone.local.", 60), txt("saved-peer", true, 60)],
            now,
        );
        add(
            &mut c,
            "127.0.0.1",
            vec![srv(54321, "phone.local.", 0)],
            now,
        );
        assert!(endpoints(&c, now).is_empty());
    }
    #[test]
    fn partial_txt_replaces_both_identity_fields_instead_of_merging() {
        let now = Instant::now();
        let mut c = Discovery::default();
        add(
            &mut c,
            "127.0.0.1",
            vec![srv(54321, "phone.local.", 60), txt("saved-peer", true, 60)],
            now,
        );
        let mut t = TXT::new();
        t.add_attribute("authTag", Some(b"x")).unwrap();
        add(
            &mut c,
            "127.0.0.1",
            vec![ResourceRecord::new(
                Name::new(INSTANCE).unwrap(),
                CLASS::IN,
                60,
                RData::TXT(t),
            )],
            now,
        );
        assert!(endpoints(&c, now).is_empty());
    }
    #[test]
    fn own_advertiser_and_untrusted_sources_are_not_connection_candidates() {
        let now = Instant::now();
        let mut c = Discovery::default();
        add(
            &mut c,
            "127.0.0.1",
            vec![
                srv(54321, "phone.local.", 60),
                txt("own-advertiser", true, 60),
            ],
            now,
        );
        add(
            &mut c,
            "192.168.1.1",
            vec![srv(54321, "phone.local.", 60), txt("saved-peer", true, 60)],
            now,
        );
        assert!(endpoints(&c, now).is_empty());
    }
    #[test]
    fn legacy_peer_trust_is_never_widened_to_loopback_or_arbitrary_ips() {
        let record = RpPairingFile::generate("legacy");
        assert!(require_pinned_peer("10.7.0.1:54321".parse().unwrap(), &record).is_err());
        for endpoint in ["127.0.0.1:54321", "[::1]:54321", "192.168.1.1:54321"] {
            assert!(require_pinned_peer(endpoint.parse().unwrap(), &record).is_err());
        }
    }
    #[tokio::test]
    async fn refused_endpoint_falls_back_without_sending_any_pairing_payload() {
        let closed = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let refused = closed.local_addr().unwrap();
        drop(closed);
        let live = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = live.local_addr().unwrap();
        let (stream, chosen) = connect_candidates(&[refused, addr]).await.unwrap();
        assert_eq!(chosen, addr);
        assert!(require_pinned_peer(chosen, &RpPairingFile::generate("legacy")).is_err());
        drop(stream);
        let (mut peer, _) = live.accept().await.unwrap();
        use tokio::io::AsyncReadExt;
        assert_eq!(peer.read(&mut [0u8; 8]).await.unwrap(), 0);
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
        let pin = RpPairingFile::generate("peer");
        record.peer_public_key = Some(pin.e_public_key);
        record.peer_identifier = Some(peer.account_id.clone());
        { let _lease = crate::record_store::lease(&dir).unwrap();
          crate::save_record(&dir, &record, &host, &peer, None).unwrap(); }
        let path = dir.join("pairing.plist");
        let mut legacy: plist::Dictionary = plist::from_file(&path).unwrap();
        legacy.insert("mirsa_schema".into(), plist::Value::Integer(1.into()));
        legacy.remove("peer_public_key"); legacy.remove("peer_identifier");
        plist::to_file_xml(&path, &legacy).unwrap();
        dir
    }
    #[test]
    fn existing_schema_one_record_loads_without_any_write() {
        let dir = fixture();
        let before = std::fs::read(dir.join("pairing.plist")).unwrap();
        let saved = load(&dir).unwrap();
        assert_eq!(saved.peer_udid, "test-udid");
        assert_eq!(std::fs::read(dir.join("pairing.plist")).unwrap(), before);
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 2);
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
    #[test]
    fn versioned_pin_roundtrip_and_malformed_missing_or_mismatched_pins_fail_closed() {
        let dir=std::env::temp_dir().join(format!("mirsa-pins-{:016x}",rand::random::<u64>()));
        let _lock=crate::record_store::lease(&dir).unwrap();
        let mut rec=RpPairingFile::generate("fixture");let phone=RpPairingFile::generate("phone");
        rec.peer_public_key=Some(phone.e_public_key);rec.peer_identifier=Some("phone".into());rec.alt_irk=Some(vec![3;16]);
        let peer=PeerDevice{account_id:"phone".into(),alt_irk:vec![3;16],model:"fixture".into(),name:"fixture".into(),remotepairing_udid:"fixture".into()};
        crate::save_record(&dir,&rec,&PairableHostInfo::generate("fixture","fixture"),&peer,None).unwrap();
        let path=dir.join("pairing.plist");let good=std::fs::read(&path).unwrap();
        for endpoint in ["127.0.0.1:1234","[::1]:1234","10.7.0.1:1234"]{
            let loaded=load(&dir).unwrap();assert!(require_pinned_peer(endpoint.parse().unwrap(),&loaded.pairing).is_ok());
        }
        assert!(require_pinned_peer("192.168.1.2:1234".parse().unwrap(),&load(&dir).unwrap().pairing).is_err());
        for case in 0..8{
            let mut root:plist::Dictionary=plist::from_bytes(&good).unwrap();
            match case{
                0=>{root.remove("peer_public_key");},
                1=>{root.remove("peer_identifier");},
                2=>{root.insert("peer_public_key".into(),plist::Value::Data(vec![0;32]));},
                3=>{root.insert("peer_public_key".into(),plist::Value::Data(vec![3;31]));},
                4=>{root.insert("peer_identifier".into(),"other".into());},
                5=>{root.insert("mirsa_schema".into(),plist::Value::Integer(3u64.into()));},
                6=>{root.insert("public_key".into(),plist::Value::Data(phone.public_key_bytes()));},
                _=>{root.insert("peer_identifier".into(),"".into());},
            }
            let mut bytes=vec![];plist::to_writer_xml(&mut bytes,&root).unwrap();std::fs::write(&path,bytes).unwrap();
            assert!(load(&dir).is_err(),"case={case}");
        }
        // A legacy backup, even with correct pins, is never an automatic fallback.
        std::fs::write(dir.join("pairing.legacy-fixture.backup"),&good).unwrap();
        std::fs::remove_file(&path).unwrap();assert!(load(&dir).is_err());
        std::fs::remove_dir_all(dir).unwrap();
    }

}
