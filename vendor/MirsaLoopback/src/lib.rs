//! Local-only packet reflector. Protocol operations belong to BoringTun.
use boringtun::{noise::{Tunn, TunnResult}, x25519::{PublicKey, StaticSecret}};
use std::{net::{UdpSocket, SocketAddr, Ipv4Addr}, sync::{Arc, atomic::{AtomicBool, AtomicU64, Ordering}}, thread::JoinHandle, time::{Duration, Instant}};

pub struct Responder {
    stop: Arc<AtomicBool>,
    last_packet: Arc<AtomicU64>,
    started: Instant,
    worker: Option<JoinHandle<()>>,
}
impl Responder {
    pub fn start(server: [u8;32], client_public: [u8;32], port: u16) -> std::io::Result<Self> {
        let socket = UdpSocket::bind((Ipv4Addr::LOCALHOST, port))?;
        socket.set_read_timeout(Some(Duration::from_millis(250)))?;
        let stop = Arc::new(AtomicBool::new(false));
        let last_packet = Arc::new(AtomicU64::new(0));
        let started = Instant::now();
        let shutdown = stop.clone();
        let activity = last_packet.clone();
        let worker = std::thread::Builder::new().name("mirsa-loopback".into()).spawn(move || {
            let mut tunnel = Tunn::new(StaticSecret::from(server), PublicKey::from(client_public), None, None, 1, None);
            let mut input = vec![0u8;65536];
            let mut output = vec![0u8;65568];
            let mut encoded = vec![0u8;65568];
            let mut peer: Option<SocketAddr> = None;
            let mut tick = Instant::now();
            while !shutdown.load(Ordering::Acquire) {
                match socket.recv_from(&mut input) {
                    Ok((len, addr)) if addr.ip().is_loopback() => {
                        let mut incoming = &input[..len];
                        // Bounded drain, only authenticated tunnel data can be reflected.
                        for _ in 0..256 {
                            match tunnel.decapsulate(Some(addr.ip()), incoming, &mut output) {
                                TunnResult::WriteToNetwork(bytes) => { let _ = socket.send_to(bytes, addr); }
                                TunnResult::WriteToTunnelV4(bytes, _) if allowed_packet(bytes) => {
                                    peer = Some(addr);
                                    activity.store(started.elapsed().as_secs() + 1, Ordering::Release);
                                    if let TunnResult::WriteToNetwork(wire) = tunnel.encapsulate(bytes, &mut encoded) {
                                        let _ = socket.send_to(wire, addr);
                                    }
                                }
                                _ => break,
                            }
                            incoming = &[];
                        }
                    }
                    Ok(_) => {},
                    Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut | std::io::ErrorKind::Interrupted) => {},
                    Err(_) => break,
                }
                if tick.elapsed() >= Duration::from_millis(250) {
                    if let (Some(addr), TunnResult::WriteToNetwork(bytes)) = (peer, tunnel.update_timers(&mut output)) {
                        let _ = socket.send_to(bytes, addr);
                    }
                    tick = Instant::now();
                }
            }
        })?;
        Ok(Self { stop, last_packet, started, worker: Some(worker) })
    }
    /// Recent authenticated inner traffic, not proof of device-service reachability.
    pub fn active(&self) -> bool {
        let last = self.last_packet.load(Ordering::Acquire);
        last != 0 && self.started.elapsed().as_secs().saturating_add(1).saturating_sub(last) < 30
    }
}
impl Drop for Responder {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(worker) = self.worker.take() { let _ = worker.join(); }
    }
}
fn allowed_packet(bytes: &[u8]) -> bool {
    bytes.len() >= 20 && bytes[0] >> 4 == 4 &&
    usize::from(bytes[0] & 15) * 4 >= 20 &&
    usize::from(u16::from_be_bytes([bytes[2], bytes[3]])) == bytes.len() &&
    bytes[12..16] == [10,7,0,10] && bytes[16..20] == [10,7,0,1]
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn packet_scope_is_exact() {
        let mut p = vec![0u8;20]; p[0] = 0x45; p[3] = 20;
        p[12..16].copy_from_slice(&[10,7,0,10]); p[16..20].copy_from_slice(&[10,7,0,1]);
        assert!(allowed_packet(&p)); p[19] = 2; assert!(!allowed_packet(&p));
        assert!(!allowed_packet(&[]));
    }
    #[test] fn authenticated_client_receives_same_scoped_packet() {
        let server_key = StaticSecret::from([41u8;32]);
        let client_key = StaticSecret::from([71u8;32]);
        let reserve = UdpSocket::bind((Ipv4Addr::LOCALHOST,0)).unwrap();
        let endpoint = reserve.local_addr().unwrap(); drop(reserve);
        let responder = Responder::start(server_key.to_bytes(), PublicKey::from(&client_key).to_bytes(), endpoint.port()).unwrap();
        let socket = UdpSocket::bind((Ipv4Addr::LOCALHOST,0)).unwrap();
        socket.connect(endpoint).unwrap();
        socket.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
        let mut client = Tunn::new(client_key, PublicKey::from(&server_key), None, None, 2, None);
        let mut wire = vec![0u8;65568]; let mut plain = vec![0u8;65568];
        if let TunnResult::WriteToNetwork(packet) = client.format_handshake_initiation(&mut wire, false) {
            socket.send(packet).unwrap();
        } else { panic!("handshake initiation missing"); }
        let n = socket.recv(&mut wire).unwrap();
        if let TunnResult::WriteToNetwork(packet) = client.decapsulate(Some(endpoint.ip()), &wire[..n], &mut plain) {
            socket.send(packet).unwrap();
        } else { panic!("handshake response rejected"); }
        let mut packet = vec![0u8;20]; packet[0]=0x45; packet[3]=20;
        packet[12..16].copy_from_slice(&[10,7,0,10]); packet[16..20].copy_from_slice(&[10,7,0,1]);
        if let TunnResult::WriteToNetwork(encoded) = client.encapsulate(&packet, &mut wire) {
            socket.send(encoded).unwrap();
        } else { panic!("established encapsulation failed"); }
        let n = socket.recv(&mut wire).unwrap();
        match client.decapsulate(Some(endpoint.ip()), &wire[..n], &mut plain) {
            TunnResult::WriteToTunnelV4(reflected, _) => assert_eq!(reflected, &packet),
            _ => panic!("reflected packet missing"),
        }
        assert!(responder.active());
    }
    #[test] fn listener_rejects_port_collision_and_releases_socket() {
        let s = UdpSocket::bind((Ipv4Addr::LOCALHOST,0)).unwrap();
        let port = s.local_addr().unwrap().port();
        assert!(Responder::start([1;32], [2;32], port).is_err()); drop(s);
        let r = Responder::start([1;32], [2;32], port).unwrap();
        assert!(!r.active()); drop(r);
        assert!(UdpSocket::bind((Ipv4Addr::LOCALHOST,port)).is_ok());
    }
}
