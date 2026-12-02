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
    net::{Ipv4Addr, SocketAddrV4, UdpSocket},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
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
    p.additional_records.extend([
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
    Ok(p.build_bytes_vec_compressed()?)
}

fn syscall_error(call: &str, err: io::Error) -> io::Error {
    io::Error::new(err.kind(), format!("{call} failed ({err})"))
}

fn bind_advertiser(preferred_port: u16, force_ephemeral: bool) -> io::Result<UdpSocket> {
    let create = || -> io::Result<Socket> {
        let socket = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))
            .map_err(|e| syscall_error("socket(AF_INET, SOCK_DGRAM, UDP)", e))?;
        socket
            .set_reuse_address(true)
            .map_err(|e| syscall_error("setsockopt(UDP, SO_REUSEADDR=1)", e))?;
        // iSH may not implement SO_REUSEPORT; the ephemeral fallback does not need it.
        if let Err(err) = socket.set_reuse_port(true) {
            eprintln!("setsockopt(UDP, SO_REUSEPORT=1) unavailable ({err}); continuing.");
        }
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
        eprintln!(
            "Ephemeral-source mDNS is experimental. iOS may ignore responses not sent from UDP 5353."
        );
    }
    udp.set_ttl(255)
        .map_err(|e| syscall_error("setsockopt(UDP, IP_TTL=255)", e))?;
    if let Err(err) = udp.set_multicast_ttl_v4(255) {
        eprintln!(
            "setsockopt(UDP, IP_MULTICAST_TTL=255) unavailable ({err}); local unicast still uses TTL 255."
        );
    }
    Ok(udp)
}

pub struct Advertisement {
    stop: Arc<AtomicBool>,
    worker: Option<std::thread::JoinHandle<()>>,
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
    pub fn start(id: &str, host: &str, port: u16, txt: &[(String, String)]) -> Result<Self> {
        // UDP connect chooses a route but sends no packet and contacts no server.
        let route = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0))
            .map_err(|e| syscall_error("bind(UDP route probe, 0.0.0.0:0)", e))?;
        route
            .connect(("224.0.0.251", 5353))
            .map_err(|e| syscall_error("connect(UDP route probe, 224.0.0.251:5353)", e))?;
        let ip = match route
            .local_addr()
            .map_err(|e| syscall_error("getsockname(UDP route probe)", e))?
            .ip()
        {
            std::net::IpAddr::V4(ip) if !ip.is_unspecified() => ip,
            _ => return Err("لا يوجد عنوان IPv4 للشبكة.".into()),
        };
        let force_ephemeral = std::env::var("MIRSA_PROBE_FORCE_EPHEMERAL").as_deref() == Ok("1");
        let udp = bind_advertiser(5353, force_ephemeral)?;
        let announce = packet(id, host, ip, port, txt, 15)?;
        let goodbye = packet(id, host, ip, port, txt, 0)?;
        let destinations = [
            SocketAddrV4::new(Ipv4Addr::new(224, 0, 0, 251), 5353),
            SocketAddrV4::new(Ipv4Addr::LOCALHOST, 5353),
            SocketAddrV4::new(ip, 5353),
        ];
        // Fail if not even one local/multicast destination accepts the write.
        let send = |bytes: &[u8]| -> io::Result<()> {
            let mut accepted = false;
            let mut error = None;
            for dst in destinations {
                match udp.send_to(bytes, dst) {
                    Ok(_) => accepted = true,
                    Err(e) => {
                        let e = syscall_error(&format!("sendto(UDP, {dst})"), e);
                        eprintln!("{e}");
                        error = Some(e);
                    }
                }
            }
            if accepted {
                Ok(())
            } else {
                Err(error.unwrap())
            }
        };
        send(&announce)?;
        println!("إعلان مرسى التجريبي يعمل. ظهور Pair with Mirsa غير مؤكد قبل فحص الآيفون.");
        println!("IPv4 {ip}");
        let stop = Arc::new(AtomicBool::new(false));
        let thread_stop = Arc::clone(&stop);
        let worker = std::thread::spawn(move || {
            let send_all = |bytes: &[u8]| {
                for dst in destinations {
                    if let Err(err) = udp.send_to(bytes, dst) {
                        eprintln!("sendto(UDP, {dst}) failed ({err})");
                    }
                }
            };
            while !thread_stop.load(Ordering::Relaxed) {
                for _ in 0..20 {
                    if thread_stop.load(Ordering::Relaxed) {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(100));
                }
                if !thread_stop.load(Ordering::Relaxed) {
                    send_all(&announce);
                }
            }
            send_all(&goodbye);
        });
        Ok(Self {
            stop,
            worker: Some(worker),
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
        assert_eq!(p.answers.len(), 1);
        assert_eq!(p.additional_records.len(), 3);
        assert!(p.has_flags(PacketFlag::AUTHORITATIVE_ANSWER));
        assert_eq!(
            p.answers[0].name.to_string(),
            PAIRABLE_HOST_SERVICE_TYPE.trim_end_matches('.')
        );
        assert!(matches!(&p.additional_records[0].rdata,RData::SRV(s) if s.port==12345));
        assert!(
            matches!(&p.additional_records[1].rdata,RData::TXT(t) if t.attributes()["name"]==Some("Mirsa".into()))
        );
    }
}
