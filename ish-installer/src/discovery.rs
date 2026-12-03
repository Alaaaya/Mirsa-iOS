// Compatibility details observed from the isolated Zeus syscall trace.
// This only sends a DNS browse and opens/closes the local tunnel socket.
// It never authenticates to, changes, or sends a command to lockdownd.
use std::net::{SocketAddr, TcpStream, UdpSocket};
use std::time::Duration;

pub fn browse() {
    let packet = browse_packet();
    if let Ok(socket) = UdpSocket::bind("0.0.0.0:0") {
        for target in ["127.0.0.1:5353", "10.7.0.1:5353"] {
            if let Err(error) = socket.send_to(&packet, target) {
                eprintln!("browse {target}: {error}");
            }
        }
    }
}

pub fn browse_packet() -> Vec<u8> {
    let mut packet = vec![0x5a, 0x4e, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0];
    for label in ["_remotepairing", "_tcp", "local"] {
        packet.push(label.len() as u8);
        packet.extend_from_slice(label.as_bytes());
    }
    packet.extend_from_slice(&[0, 0, 12, 0, 1]);
    packet
}

pub fn check_tunnel() -> bool {
    let target: SocketAddr = "10.7.0.1:62078".parse().expect("literal address");
    match TcpStream::connect_timeout(&target, Duration::from_millis(100)) {
        Ok(_) => {
            eprintln!("LocalDevVPN lockdownd socket answers");
            true
        }
        Err(error) => {
            eprintln!("LocalDevVPN socket: {error}");
            false
        }
    }
}

pub fn listener() -> std::io::Result<tokio::net::TcpListener> {
    use socket2::{Domain, Protocol, Socket, Type};
    let ipv6 = || {
        let socket = Socket::new(Domain::IPV6, Type::STREAM, Some(Protocol::TCP))?;
        socket.set_reuse_address(true)?;
        socket.set_only_v6(false)?;
        socket.bind(&"[::]:0".parse::<SocketAddr>().expect("literal").into())?;
        socket.listen(16)?;
        socket.set_nonblocking(true)?;
        tokio::net::TcpListener::from_std(socket.into())
    };
    ipv6().or_else(|error: std::io::Error| {
        eprintln!("dual-stack listener unavailable: {error}, trying IPv4");
        let listener = std::net::TcpListener::bind("0.0.0.0:0")?;
        listener.set_nonblocking(true)?;
        tokio::net::TcpListener::from_std(listener)
    })
}

// Dual-stack accept reports IPv4 peers as ::ffff:a.b.c.d on Linux/iSH.
// Canonicalize before enforcing the fixed local-route allowlist.
pub fn pairing_source_allowed(ip: std::net::IpAddr) -> bool {
    let canonical = match ip {
        std::net::IpAddr::V6(v6) => v6.to_ipv4_mapped()
            .map(std::net::IpAddr::V4).unwrap_or(std::net::IpAddr::V6(v6)),
        v4 => v4,
    };
    ["127.0.0.1".parse::<std::net::IpAddr>().unwrap(),
     "::1".parse().unwrap(), "10.7.0.1".parse().unwrap()].contains(&canonical)
}

#[cfg(test)]
mod tests {
    #[test]
    fn browse_matches_captured_zeus_query() {
        assert_eq!(
            super::browse_packet(),
            b"ZN\0\0\0\x01\0\0\0\0\0\0\x0e_remotepairing\x04_tcp\x05local\0\0\x0c\0\x01"
        );
    }

    #[tokio::test]
    async fn listener_accepts_ipv4_on_dual_stack() {
        let listener = super::listener().unwrap();
        let peer =
            tokio::net::TcpStream::connect(("127.0.0.1", listener.local_addr().unwrap().port()))
                .await
                .unwrap();
        let (accepted, _) = listener.accept().await.unwrap();
        assert!(super::pairing_source_allowed(accepted.peer_addr().unwrap().ip()),
            "real dual-stack accepted peer must survive source filter");
        assert_eq!(
            peer.local_addr().unwrap().port(),
            accepted.peer_addr().unwrap().port()
        );
    }
}

// Three consecutive failed probes are advisory, not proof that VPN is off.
#[derive(Default)]
pub struct TunnelStatus {
    failures: u8,
    warned: bool,
}
impl TunnelStatus {
    pub fn observe(&mut self, reachable: bool) -> Option<bool> {
        if reachable {
            self.failures = 0;
            if self.warned {
                self.warned = false;
                return Some(true);
            }
        } else {
            self.failures = self.failures.saturating_add(1);
            if self.failures >= 3 && !self.warned {
                self.warned = true;
                return Some(false);
            }
        }
        None
    }
}
#[cfg(test)]
mod tunnel_tests {
    use super::TunnelStatus;
    #[test]
    fn debounce_recover_and_rearm() {
        let mut state = TunnelStatus::default();
        assert_eq!(state.observe(false), None);
        assert_eq!(state.observe(false), None);
        assert_eq!(state.observe(true), None);
        for _ in 0..2 {
            assert_eq!(state.observe(false), None);
        }
        assert_eq!(state.observe(false), Some(false));
        assert_eq!(state.observe(false), None);
        assert_eq!(state.observe(true), Some(true));
        assert_eq!(state.observe(true), None);
        for _ in 0..2 {
            assert_eq!(state.observe(false), None);
        }
        assert_eq!(state.observe(false), Some(false));
    }
}

#[cfg(test)]
mod source_tests {
    #[test]
    fn fixed_allowlist_normalizes_only_ipv4_mapped_addresses() {
        for addr in ["127.0.0.1", "::1", "10.7.0.1", "::ffff:127.0.0.1", "::ffff:10.7.0.1"] {
            assert!(super::pairing_source_allowed(addr.parse().unwrap()), "{addr}");
        }
        for addr in ["192.168.1.1", "::ffff:192.168.1.1", "127.0.0.2", "::127.0.0.1", "10.7.0.2", "::", "0.0.0.0"] {
            assert!(!super::pairing_source_allowed(addr.parse().unwrap()), "{addr}");
        }
    }
}
