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
        let route = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0))?;
        route.connect(("224.0.0.251", 5353))?;
        let ip = match route.local_addr()?.ip() {
            std::net::IpAddr::V4(ip) if !ip.is_unspecified() => ip,
            _ => return Err("لا يوجد عنوان IPv4 للشبكة.".into()),
        };
        let socket = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
        socket.set_reuse_address(true)?;
        socket.bind(&SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, 5353).into())?;
        socket.set_ttl_v4(255)?;
        // May fail on stock iSH. Unicast still uses the supported IP_TTL above.
        if let Err(err) = socket.set_multicast_ttl_v4(255) {
            eprintln!(
                "Multicast TTL unavailable ({err}); same-device unicast probe remains experimental."
            );
        }
        let udp: UdpSocket = socket.into();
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
                    Err(e) => error = Some(e),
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
                    let _ = udp.send_to(bytes, dst);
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
