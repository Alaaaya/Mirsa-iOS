// Minimal send-only DNS-SD announcements for same-device iSH experiments.
// Stock iSH lacks IP_ADD_MEMBERSHIP/IP_MULTICAST_IF; do not depend on either.
// Uses a maintained DNS encoder rather than hand-built DNS wire packets.
use crate::{PAIRABLE_HOST_SERVICE_TYPE, Result};
use simple_dns::{
    CLASS, Name, Packet, PacketFlag, ResourceRecord,
    rdata::{A, PTR, RData, SRV, TXT},
};
use socket2::{Domain, Protocol, Socket, Type};
use std::{
    io,
    net::{Ipv4Addr, Ipv6Addr, SocketAddr, SocketAddrV4, UdpSocket},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

fn packet(
    id: &str,
    host: &str,
    ip: Ipv4Addr,
    port: u16,
    txt: &[(String, String)],
    ttl: u32,
) -> Result<Vec<u8>> {
    let service = Name::new(PAIRABLE_HOST_SERVICE_TYPE)?;
    let instance_text = format!("{id}.{PAIRABLE_HOST_SERVICE_TYPE}");
    let instance = Name::new(&instance_text)?;
    let hostname = Name::new(host)?;
    let mut props = TXT::new();
    for (key, val) in txt {
        props.add_attribute(key, Some(val.as_bytes()))?;
    }
    let mut p = Packet::new_reply(0);
    p.set_flags(PacketFlag::AUTHORITATIVE_ANSWER);
    p.answers.push(ResourceRecord::new(
        service,
        CLASS::IN,
        ttl,
        RData::PTR(PTR(instance.clone())),
    ));
    p.answers.extend([
        ResourceRecord::new(
            instance.clone(),
            CLASS::IN,
            ttl,
            RData::SRV(SRV {
                priority: 0,
                weight: 0,
                port,
                target: hostname.clone(),
            }),
        )
        .with_cache_flush(true),
        ResourceRecord::new(instance, CLASS::IN, ttl, RData::TXT(props)).with_cache_flush(true),
        ResourceRecord::new(
            hostname,
            CLASS::IN,
            ttl,
            RData::A(A {
                address: u32::from(ip),
            }),
        )
        .with_cache_flush(true),
    ]);
    p.answers.push(ResourceRecord::new(
        Name::new("_services._dns-sd._udp.local.")?,
        CLASS::IN,
        ttl,
        RData::PTR(PTR(Name::new(PAIRABLE_HOST_SERVICE_TYPE)?)),
    ));
    Ok(p.build_bytes_vec()?)
}

fn syscall_error(call: &str, err: io::Error) -> io::Error {
    io::Error::new(err.kind(), format!("{call} failed ({err})"))
}

fn bind_advertiser(preferred_port: u16, force_ephemeral: bool) -> io::Result<UdpSocket> {
    let create = || -> io::Result<Socket> {
        let socket = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))
            .map_err(|e| syscall_error("socket(AF_INET, SOCK_DGRAM, UDP)", e))?;
        Ok(socket)
    };
    let mut socket = create()?;
    let primary = SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, preferred_port);
    if !force_ephemeral {
        match socket.bind(&primary.into()) {
            Ok(()) => {}
            Err(err)
                if matches!(
                    err.kind(),
                    io::ErrorKind::AddrInUse | io::ErrorKind::PermissionDenied
                ) =>
            {
                eprintln!(
                    "bind(UDP, {primary}) failed ({err}); switching to an ephemeral source port."
                );
                socket = create()?;
                socket
                    .bind(&SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, 0).into())
                    .map_err(|e| syscall_error("bind(UDP, 0.0.0.0:0) fallback", e))?;
            }
            Err(err) => return Err(syscall_error(&format!("bind(UDP, {primary})"), err)),
        }
    } else {
        socket
            .bind(&SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, 0).into())
            .map_err(|e| syscall_error("bind(UDP, 0.0.0.0:0) forced fallback", e))?;
    }
    let udp: UdpSocket = socket.into();
    let local = udp
        .local_addr()
        .map_err(|e| syscall_error("getsockname(UDP advertiser)", e))?;
    println!("UDP announcement source {local}, destination port 5353");
    if local.port() != 5353 {
        eprintln!("Ephemeral UDP source matches the captured Zeus announcement path.");
    }
    Ok(udp)
}

/// Resolve the iPhone's real Bonjour hostname, just as Zeus does. Advertising
/// an invented SRV target is observably different from its successful path.
fn reverse_hostname(ip: Ipv4Addr) -> Option<String> {
    let [a, b, c, d] = ip.octets();
    let reverse = format!("{d}.{c}.{b}.{a}.in-addr.arpa.");
    let mut query = Packet::new_query(0x5a4e);
    query.questions.push(simple_dns::Question::new(
        Name::new(&reverse).ok()?,
        simple_dns::QTYPE::TYPE(simple_dns::TYPE::PTR),
        simple_dns::QCLASS::CLASS(CLASS::IN),
        false,
    ));
    let bytes = query.build_bytes_vec().ok()?;
    let socket = UdpSocket::bind(("0.0.0.0", 0)).ok()?;
    socket.set_nonblocking(true).ok()?;
    for target in [
        SocketAddrV4::new(ip, 5353),
        SocketAddrV4::new(Ipv4Addr::LOCALHOST, 5353),
    ] {
        let _ = socket.send_to(&bytes, target);
    }
    let deadline = std::time::Instant::now() + std::time::Duration::from_millis(300);
    let mut buffer = [0u8; 4096];
    while std::time::Instant::now() < deadline {
        if let Ok((n, _)) = socket.recv_from(&mut buffer) {
            if let Some(host) = ptr_hostname(&buffer[..n], &reverse) {
                return Some(host);
            }
        }
        crate::compat::sleep(std::time::Duration::from_millis(10));
    }
    None
}

fn ptr_hostname(bytes: &[u8], reverse: &str) -> Option<String> {
    let packet = Packet::parse(bytes).ok()?;
    if !packet.has_flags(PacketFlag::RESPONSE) {
        return None;
    }
    for rr in packet
        .answers
        .iter()
        .chain(packet.additional_records.iter())
    {
        if rr.name.to_string().trim_end_matches('.') != reverse.trim_end_matches('.') {
            continue;
        }
        if let RData::PTR(ptr) = &rr.rdata {
            let host = ptr.0.to_string();
            // Only Bonjour hostnames may become the SRV target, never arbitrary DNS names.
            if host
                .to_ascii_lowercase()
                .trim_end_matches('.')
                .ends_with(".local")
            {
                return Some(format!("{}.", host.trim_end_matches('.')));
            }
        }
    }
    None
}

pub struct Advertisement {
    stop: Arc<AtomicBool>,
    worker: Option<std::thread::JoinHandle<()>>,
    refresh: Arc<AtomicBool>,
}
impl Drop for Advertisement {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}
impl Advertisement {
    pub fn refresh(&self) {
        self.refresh.store(true, Ordering::Relaxed);
    }
    pub fn start(id: &str, host: &str, port: u16, txt: &[(String, String)]) -> Result<Self> {
        // Pairing advertisement must work on cellular too. Multicast is optional.
        // Loopback IPv4 and IPv6 are independent local delivery paths. Never wait
        // for Wi-Fi and never hardcode an assumed LocalDevVPN peer address.
        let force_ephemeral = std::env::var("MIRSA_PROBE_FORCE_EPHEMERAL").as_deref() == Ok("1");
        let udp = bind_advertiser(5353, true)?;
        let _ = force_ephemeral; // Captured Zeus uses ephemeral source ports.
        let local_only = std::env::var("MIRSA_PROBE_LOCAL_ONLY").as_deref() == Ok("1");
        let udp6 = match UdpSocket::bind((Ipv6Addr::UNSPECIFIED, 0)) {
            Ok(s) => {
                println!(
                    "UDP IPv6 announcement source {}, destination [::1]:5353",
                    s.local_addr()?
                );
                Some(s)
            }
            Err(e) => {
                eprintln!("bind(UDP IPv6, [::]:0) failed ({e}); IPv4 remains active.");
                None
            }
        };
        let receivers: Vec<UdpSocket> = std::iter::once(&udp)
            .chain(udp6.iter())
            .filter_map(|socket| socket.try_clone().ok())
            .inspect(|socket| {
                let _ = socket.set_nonblocking(true);
            })
            .collect();
        let id = id.to_owned();
        let host = host.to_owned();
        let txt = txt.to_vec();
        let mut last_error = String::new();
        let mut last_ip = None;
        let mut real_hostname: Option<String> = None;
        let refresh = Arc::new(AtomicBool::new(false));
        let thread_refresh = Arc::clone(&refresh);
        let mut last_send = Instant::now();
        let mut send_all = move |ttl: u32| {
            crate::diagnostics::gap("advertisement", last_send.elapsed());
            last_send = Instant::now();
            crate::diagnostics::round();
            let force_refresh = thread_refresh.swap(false, Ordering::Relaxed);
            // UDP connect only selects a route; it transmits no public traffic.
            let mut ip = Ipv4Addr::LOCALHOST;
            for destination in [("224.0.0.251", 5353), ("1.1.1.1", 53)] {
                if let Ok(route) = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)) {
                    if route.connect(destination).is_ok() {
                        if let Ok(SocketAddr::V4(local)) = route.local_addr() {
                            if !local.ip().is_unspecified() {
                                ip = *local.ip();
                                break;
                            }
                        }
                    }
                }
            }
            if ttl != 0 && (last_ip != Some(ip) || force_refresh) {
                println!("Pairing address IPv4 {ip} (route refreshed; Wi-Fi not required)");
                real_hostname = reverse_hostname(ip);
                println!("Bonjour SRV target {:?}", real_hostname);
                last_ip = Some(ip);
            }
            let wire = match packet(
                &id,
                real_hostname.as_deref().unwrap_or(&host),
                ip,
                port,
                &txt,
                ttl,
            ) {
                Ok(p) => p,
                Err(e) => {
                    eprintln!("encode(DNS-SD, destination port 5353) failed ({e})");
                    return;
                }
            };
            let wire = if real_hostname.is_some() {
                let mut parsed = Packet::parse(&wire).expect("own packet");
                parsed.answers.retain(|r| !matches!(r.rdata, RData::A(_)));
                parsed.build_bytes_vec().expect("own packet")
            } else {
                wire
            };
            let mut reversed = Packet::parse(&wire).expect("own encoded DNS packet");
            let ptr = reversed.answers.remove(0);
            reversed
                .answers
                .insert(if real_hostname.is_some() { 2 } else { 3 }, ptr);
            let other = reversed
                .build_bytes_vec()
                .expect("own DNS packet reordering");
            let destinations = [
                SocketAddrV4::new(ip, 5353),
                SocketAddrV4::new(Ipv4Addr::LOCALHOST, 5353),
            ];
            let mut errors = Vec::new();
            for bytes in [&wire, &other] {
                // Try local paths first even if multicast is unreachable.
                for dst in destinations {
                    if local_only && dst.ip().is_multicast() {
                        continue;
                    }
                    let result = udp.send_to(bytes, dst);
                    crate::diagnostics::sent(false, result.is_ok());
                    if let Err(e) = result {
                        errors.push(format!("sendto(UDP, {dst}) failed ({e})"));
                    }
                }
                if let Some(s) = &udp6 {
                    let result = s.send_to(bytes, (Ipv6Addr::LOCALHOST, 5353));
                    crate::diagnostics::sent(true, result.is_ok());
                    if let Err(e) = result {
                        errors.push(format!("sendto(UDP IPv6, [::1]:5353) failed ({e})"));
                    }
                }
            }
            errors.sort();
            errors.dedup();
            let current = errors.join("\n");
            if current != last_error {
                if current.is_empty() && !last_error.is_empty() {
                    println!("تعافى إرسال الإعلان. ما زلت بانتظار الاقتران.");
                } else if !current.is_empty() {
                    eprintln!("{current}");
                }
                last_error = current;
            }
        };
        send_all(600);
        println!(
            "إعلان مرسى عبر loopback يعمل تجريبياً. لا تنتظر Wi-Fi. ظهور Pair with Mirsa يحتاج فحص الآيفون."
        );
        let stop = Arc::new(AtomicBool::new(false));
        let thread_stop = Arc::clone(&stop);
        let worker = std::thread::spawn(move || {
            let mut next = Instant::now() + Duration::from_millis(250);
            let mut buffer = [0u8; 4096];
            while !thread_stop.load(Ordering::Relaxed) {
                let mut queried = false;
                for socket in &receivers {
                    // Bound work prevents local DNS traffic from starving shutdown.
                    for _ in 0..8 {
                        match socket.recv_from(&mut buffer) {
                            Ok((len, _)) => {
                                queried |= Packet::parse(&buffer[..len]).is_ok_and(|packet| {
                                    packet.questions.iter().any(|q| {
                                        q.qname.to_string().trim_end_matches('.')
                                            == PAIRABLE_HOST_SERVICE_TYPE.trim_end_matches('.')
                                    })
                                });
                            }
                            Err(_) => break,
                        }
                    }
                }
                if Instant::now() >= next {
                    send_all(600);
                    next = Instant::now() + Duration::from_millis(250);
                } else if queried {
                    send_all(600);
                }
                crate::compat::sleep(Duration::from_millis(25));
            }
            send_all(0);
        });
        Ok(Self {
            stop,
            worker: Some(worker),
            refresh,
        })
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn occupied_port_uses_ephemeral_fallback() {
        let blocker = UdpSocket::bind(("0.0.0.0", 0)).unwrap();
        let occupied = blocker.local_addr().unwrap().port();
        let advertiser = bind_advertiser(occupied, false).unwrap();
        assert_ne!(advertiser.local_addr().unwrap().port(), occupied);
        let sink = UdpSocket::bind(("127.0.0.1", 0)).unwrap();
        sink.set_read_timeout(Some(Duration::from_secs(1))).unwrap();
        advertiser
            .send_to(b"fallback", sink.local_addr().unwrap())
            .unwrap();
        let mut buf = [0; 8];
        let (count, source) = sink.recv_from(&mut buf).unwrap();
        assert_eq!(&buf[..count], b"fallback");
        assert_eq!(source.port(), advertiser.local_addr().unwrap().port());
    }

    #[test]
    fn forced_ephemeral_is_valid() {
        let advertiser = bind_advertiser(5353, true).unwrap();
        assert_ne!(advertiser.local_addr().unwrap().port(), 0);
    }

    #[test]
    fn exact_captured_zeus_wire_format() {
        let txt = [
            ("name", "Zeus 4531"),
            ("identifier", "f13bfb63-2377-394d-8287-fadf655055ed"),
            ("authTag", "7AkvrSpQ"),
            ("model", "Mac17,7"),
            ("flags", "1"),
            ("ver", "26"),
            ("minVer", "17"),
        ]
        .map(|(k, v)| (k.into(), v.into()));
        let wire = packet(
            "f13bfb63-2377-394d-8287-fadf655055ed",
            "Zeus-4531.local.",
            Ipv4Addr::LOCALHOST,
            61295,
            &txt,
            600,
        )
        .unwrap();
        assert_eq!(
            wire.as_slice(),
            include_bytes!("../tests/fixtures/zeus-announcement.bin")
        );
        let mut parsed = Packet::parse(&wire).unwrap();
        let ptr = parsed.answers.remove(0);
        parsed.answers.insert(3, ptr);
        assert_eq!(
            parsed.build_bytes_vec().unwrap().as_slice(),
            include_bytes!("../tests/fixtures/zeus-announcement-alt.bin")
        );
    }

    #[test]
    fn accepts_only_matching_bonjour_ptr() {
        let rev = "2.50.168.192.in-addr.arpa.";
        let mut reply = Packet::new_reply(0x5a4e);
        reply.answers.push(ResourceRecord::new(
            Name::new(rev).unwrap(),
            CLASS::IN,
            120,
            RData::PTR(PTR(Name::new("Actual-iPhone.local.").unwrap())),
        ));
        let bytes = reply.build_bytes_vec().unwrap();
        assert_eq!(
            ptr_hostname(&bytes, rev).as_deref(),
            Some("Actual-iPhone.local.")
        );
        assert_eq!(ptr_hostname(&bytes, "9.9.9.9.in-addr.arpa."), None);
    }
    #[test]
    fn actual_resolved_zeus_runtime_packet() {
        let txt = [
            ("name", "Zeus F42F"),
            ("identifier", "54bebf0d-3efc-33a5-a1e2-b590a06c1f70"),
            ("authTag", "sC/aQDCY"),
            ("model", "Mac17,7"),
            ("flags", "1"),
            ("ver", "26"),
            ("minVer", "17"),
        ]
        .map(|(k, v)| (k.into(), v.into()));
        let wire = packet(
            "54bebf0d-3efc-33a5-a1e2-b590a06c1f70",
            "Lab-iPhone.local.",
            Ipv4Addr::new(192, 168, 50, 2),
            57657,
            &txt,
            600,
        )
        .unwrap();
        let mut parsed = Packet::parse(&wire).unwrap();
        parsed.answers.retain(|rr| !matches!(rr.rdata, RData::A(_)));
        assert_eq!(
            parsed.build_bytes_vec().unwrap(),
            include_bytes!("../tests/fixtures/zeus-resolved-12-33-16-12.bin")
        );
        let ptr = parsed.answers.remove(0);
        parsed.answers.insert(2, ptr);
        assert_eq!(
            parsed.build_bytes_vec().unwrap(),
            include_bytes!("../tests/fixtures/zeus-resolved-33-16-12-12.bin")
        );
    }

    #[test]
    fn dns_sd_roundtrip() {
        let wire = packet(
            "test-id",
            "mirsa-test.local.",
            Ipv4Addr::new(10, 0, 0, 2),
            12345,
            &[("name".into(), "Mirsa".into())],
            15,
        )
        .unwrap();
        let p = Packet::parse(&wire).unwrap();
        assert_eq!(p.answers.len(), 5);
        assert_eq!(p.additional_records.len(), 0);
        assert!(p.has_flags(PacketFlag::AUTHORITATIVE_ANSWER));
        assert_eq!(
            p.answers[0].name.to_string(),
            PAIRABLE_HOST_SERVICE_TYPE.trim_end_matches('.')
        );
        assert!(matches!(&p.answers[1].rdata,RData::SRV(s) if s.port==12345));
        assert!(
            matches!(&p.answers[2].rdata,RData::TXT(t) if t.attributes()["name"]==Some("Mirsa".into()))
        );
    }
}
