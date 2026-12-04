//! Private async-only extraction from the existing vendored idevice-ffi.
//! Source: rust-core/vendor/idevice-ffi/src/tunnel_provider.rs.
//! Candidate sweep, budgets, TLS-PSK, listener replacement and failure
//! classification are unchanged. No exported C wrappers or USB entrypoints.
//! All cryptographic and protocol operations remain in vendored idevice.
use std::io::ErrorKind;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};
use idevice::RemoteXpcClient;
use idevice::remote_pairing::{
    CdTunnel, RemotePairingClient, RpPairingSocket, RpPairingSocketProvider,
};
use idevice::{
    IdeviceError, ReadWrite, rsd::RsdHandshake,
    tcp::handle::AdapterHandle as TcpAdapterHandle,
};
use tokio::net::TcpStream;
use tracing::{info,warn};

// ---------------------------------------------------------------------------
// Tunnel dial — candidate hosts, instrumentation, failure classification
// ---------------------------------------------------------------------------

/// Why a tunnel attempt ultimately failed, so the caller can say something more
/// useful than whichever OS error happened to come last. Written through the
/// `out_failure_kind` argument of [`tunnel_create_rppairing_multihost`].
///
/// The raw error still comes back in the `IdeviceFfiError` message, and every
/// step is logged as it happens; this only says *which* wall was hit.
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum TunnelFailureKind {
    /// No failure — the tunnel came up.
    TunnelFailureNone = 0,
    /// The device's RSD port never answered, so nothing below it was attempted.
    TunnelFailureRsdUnreachable = 1,
    /// RSD answered but pair-verify was refused: this pairing file no longer
    /// matches the device.
    TunnelFailurePairVerify = 2,
    /// The port `createListener` opened was unreachable — refused outright, or
    /// dropped with no answer — on the very host RSD had just answered on,
    /// while RSD itself kept working. The device is there; the route in front
    /// of it forwards some ports and not others. Also covers the case where
    /// every candidate refused.
    TunnelFailureHostsRefused = 3,
    /// Candidates swallowed the connection: no refusal, no answer.
    TunnelFailureTimeout = 4,
    /// A candidate accepted the TCP connection but the TLS-PSK or CDTunnel
    /// handshake on top of it failed.
    TunnelFailureTlsHandshake = 5,
    /// Anything else — the RSD handshake inside the tunnel, a parse failure, …
    TunnelFailureOther = 6,
}

/// Where a candidate host came from, named in the dial log so a failing run
/// says which addresses were tried and why each one was on the list.
#[derive(Clone, Copy)]
#[allow(dead_code)]
enum HostSource {
    SessionCache,
    RsdPeer,
    LoopbackDefault,
    PairingInterface,
}

impl HostSource {
    fn label(self) -> &'static str {
        match self {
            HostSource::SessionCache => "cached from this session's first tunnel",
            HostSource::RsdPeer => "RSD peer address",
            HostSource::LoopbackDefault => "hardcoded default",
            HostSource::PairingInterface => "pairing session's local interface",
        }
    }
}

/// Total wall clock the whole candidate sweep may spend, across every round.
const DIAL_BUDGET: Duration = Duration::from_secs(18);

/// Cap on a single `connect()`.
///
/// Every candidate is a local address — loopback, the VPN's peer, this device's
/// own LAN address — so a listener that is up answers in single-digit
/// milliseconds. This is not a latency allowance, it is only there so a host
/// that black-holes the SYN can't stall the candidates behind it.
const DIAL_ATTEMPT_TIMEOUT: Duration = Duration::from_millis(800);

/// Pause between rounds. The device's listener is occasionally not accepting
/// yet when `createListener` returns, which is the only thing dialling the same
/// host again can fix.
const DIAL_ROUND_DELAY: Duration = Duration::from_millis(700);

/// Rounds over the whole candidate list, so each candidate gets this many
/// attempts in total.
const DIAL_MAX_ROUNDS: u32 = 6;

/// Cap on TLS-PSK/CDTunnel handshakes attempted in one sweep. Each one burns
/// the listener `createListener` opened and needs a replacement, so this bounds
/// how many replacements a device that keeps rejecting us is asked for.
const DIAL_MAX_HANDSHAKES: u32 = 3;

/// The host that worked, remembered so later tunnels in the same session dial
/// it first instead of re-walking the list. Process-wide: the process is the
/// session, and a wrong guess here only costs one refused connect.
static CACHED_TUNNEL_HOST: Mutex<Option<IpAddr>> = Mutex::new(None);

/// A failed tunnel attempt: the raw error for the log, and what kind of failure
/// it was for what the user is told.
pub struct TunnelFailure {
    pub kind: TunnelFailureKind,
    pub error: IdeviceError,
}

impl TunnelFailure {
    pub fn new(kind: TunnelFailureKind, error: IdeviceError) -> Self {
        Self { kind, error }
    }

    pub fn other(error: IdeviceError) -> Self {
        Self::new(TunnelFailureKind::TunnelFailureOther, error)
    }
}

/// `createListener` hands back a port and no host, so the host has to be
/// guessed. These are the guesses, best first, without duplicates.
fn tunnel_host_candidates(rsd_host: IpAddr, extra: &[IpAddr]) -> Vec<(IpAddr, HostSource)> {
    let mut out: Vec<(IpAddr, HostSource)> = Vec::new();
    fn push(out: &mut Vec<(IpAddr, HostSource)>, ip: IpAddr, source: HostSource) {
        if !out.iter().any(|(seen, _)| *seen == ip) {
            out.push((ip, source));
        }
    }

    // A host that already worked goes first, but the rest stay behind it: a VPN
    // reconnect can renumber the tunnel under a cached address.
    if let Ok(cached) = CACHED_TUNNEL_HOST.lock() {
        if let Some(ip) = *cached {
            push(&mut out, ip, HostSource::SessionCache);
        }
    }
    push(&mut out, rsd_host, HostSource::RsdPeer);
    #[cfg(not(target_os = "ios"))]
    push(
        &mut out,
        IpAddr::V4(Ipv4Addr::LOCALHOST),
        HostSource::LoopbackDefault,
    );
    for ip in extra {
        if !ip.is_loopback() {
            push(&mut out, *ip, HostSource::PairingInterface);
        }
    }
    out
}

/// How one dial of one candidate ended.
enum DialOutcome {
    Connected(TcpStream),
    /// Actively refused — nothing is bound to that address:port right now.
    Refused(std::io::Error),
    /// No answer and no refusal before the attempt's cap ran out.
    TimedOut,
    /// Some other socket error (no route, permission denied, …).
    Failed(std::io::Error),
}

/// The last thing a candidate did, kept per candidate so the failure summary
/// reports where the sweep ended up rather than one line per round.
#[derive(Clone)]
enum CandidateState {
    Refused,
    TimedOut,
    Failed(String),
    /// Reached the listener, but the TLS-PSK/CDTunnel handshake on top of it
    /// was rejected.
    HandshakeFailed,
}

impl CandidateState {
    fn describe(&self) -> &str {
        match self {
            CandidateState::Refused => "refused",
            CandidateState::TimedOut => "timed out",
            CandidateState::Failed(text) => text,
            CandidateState::HandshakeFailed => "accepted but failed the TLS handshake",
        }
    }
}

/// Dial one candidate once, logging the attempt before it is made and its
/// failure at the point it happens.
async fn dial_once(
    addr: SocketAddr,
    source: HostSource,
    index: usize,
    total: usize,
    round: u32,
    left: Duration,
) -> DialOutcome {
    info!(
        "tunnel dial: connecting to {addr} — host from {}, candidate {}/{total}, \
         round {round}/{DIAL_MAX_ROUNDS} ({:.1}s left in the dial budget)",
        source.label(),
        index + 1,
        left.as_secs_f64()
    );

    let cap = left.min(DIAL_ATTEMPT_TIMEOUT);
    match tokio::time::timeout(cap, TcpStream::connect(addr)).await {
        Ok(Ok(stream)) => {
            info!("tunnel dial: {addr} accepted the connection in round {round}");
            DialOutcome::Connected(stream)
        }
        Ok(Err(e)) => {
            // Logged here, not once the sweep drains, so the console shows
            // which address produced which errno as it happens.
            warn!(
                "tunnel dial: {addr} failed in round {round}: {e} (kind {:?}, os error {:?})",
                e.kind(),
                e.raw_os_error()
            );
            if e.kind() == ErrorKind::ConnectionRefused {
                DialOutcome::Refused(e)
            } else {
                DialOutcome::Failed(e)
            }
        }
        Err(_) => {
            warn!(
                "tunnel dial: {addr} did not answer within {:.1}s in round {round} — \
                 no refusal either, so the connection is being dropped rather than rejected",
                cap.as_secs_f64()
            );
            DialOutcome::TimedOut
        }
    }
}

/// Turn a live CDTunnel into the adapter + RSD handshake every `_connect_rsd`
/// function expects.
async fn adapter_over_tunnel<S: ReadWrite + 'static>(
    tunnel: CdTunnel<S>,
) -> Result<(TcpAdapterHandle, RsdHandshake), TunnelFailure> {
    let client_ip: IpAddr = tunnel
        .info
        .client_address
        .parse()
        .map_err(|e| TunnelFailure::other(IdeviceError::InternalError(format!("{e}"))))?;
    let server_ip: IpAddr = tunnel
        .info
        .server_address
        .parse()
        .map_err(|e| TunnelFailure::other(IdeviceError::InternalError(format!("{e}"))))?;
    let mtu = tunnel.info.mtu as usize;
    let rsd_port = tunnel.info.server_rsd_port;

    let raw = tunnel.into_inner();
    let mut adapter = idevice::tcp::adapter::Adapter::new(Box::new(raw), client_ip, server_ip);
    adapter.set_mss(mtu.saturating_sub(60));
    let mut adapter = adapter.to_async_handle();

    info!("tunnel dial: tunnel up (client {client_ip}, server {server_ip}, mtu {mtu}); connecting to RSD on port {rsd_port} inside it");
    let rsd_stream = adapter
        .connect(rsd_port)
        .await
        .map_err(|e| TunnelFailure::other(IdeviceError::InternalError(format!("{e}"))))?;
    let handshake = RsdHandshake::new(rsd_stream)
        .await
        .map_err(TunnelFailure::other)?;

    Ok((adapter, handshake))
}

/// Shared logic: given a connected & paired `RemotePairingClient`, create the
/// TLS-PSK tunnel and return adapter + handshake.
///
/// `createListener` returns the port the device opened but not the host to
/// reach it on, so the host is guessed — the address RSD was reached at first,
/// then loopback, then whatever local interface the caller supplied. A
/// loopback VPN that forwards the RSD port but not the ephemeral one the device
/// just picked refuses all of them, which is what the failure kind is for.
///
/// The list is swept **breadth-first**: one attempt at every candidate, then
/// round again, rather than spending one candidate's whole retry allowance
/// before looking at the next. Depth-first put ten seconds of dead candidates —
/// a black-holed SYN waited out twice, then a refusal re-tried five more times —
/// in front of the address that does answer, and the listener the device opens
/// does not survive that: it accepted the connection and then rejected the
/// tunnel handshake on top of it. Breadth-first reaches a live listener inside
/// the first round, while still giving a listener that isn't accepting yet the
/// same number of attempts it had before.
async fn finish_tunnel(
    rpc: &mut RemotePairingClient<impl RpPairingSocketProvider>,
    connect_addr: SocketAddr,
    extra_hosts: &[IpAddr],
) -> Result<(TcpAdapterHandle, RsdHandshake), TunnelFailure> {
    use idevice::remote_pairing::connect_tls_psk_tunnel_native;

    let mut tunnel_port = rpc
        .create_tcp_listener()
        .await
        .map_err(TunnelFailure::other)?;
    let candidates = tunnel_host_candidates(connect_addr.ip(), extra_hosts);
    info!(
        "tunnel dial: createListener opened port {tunnel_port} and named no host; \
         trying {} candidate(s) over up to {DIAL_MAX_ROUNDS} round(s) within {:.0}s: {}",
        candidates.len(),
        DIAL_BUDGET.as_secs_f64(),
        candidates
            .iter()
            .map(|(ip, source)| format!("{ip} ({})", source.label()))
            .collect::<Vec<_>>()
            .join(", ")
    );

    let started = Instant::now();
    let deadline = started + DIAL_BUDGET;
    let mut handshakes = 0u32;
    let mut states: Vec<Option<CandidateState>> = vec![None; candidates.len()];
    let mut last: Option<IdeviceError> = None;
    // Whether the host RSD answered on was dialled at all, and whether the
    // tunnel port was ever reached on it.
    let mut rsd_peer_tried = false;
    let mut rsd_peer_connected = false;

    'sweep: for round in 1..=DIAL_MAX_ROUNDS {
        // Index-based, because a rejected handshake steps back onto the same
        // candidate rather than advancing.
        let mut index = 0usize;
        while index < candidates.len() {
            let (host, source) = &candidates[index];
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                warn!(
                    "tunnel dial: {:.0}s budget spent in round {round}; stopping",
                    DIAL_BUDGET.as_secs_f64()
                );
                break 'sweep;
            }
            let addr = SocketAddr::new(*host, tunnel_port);
            if matches!(source, HostSource::RsdPeer) {
                rsd_peer_tried = true;
            }

            let stream = match dial_once(addr, *source, index, candidates.len(), round, left).await
            {
                DialOutcome::Connected(stream) => stream,
                DialOutcome::Refused(e) => {
                    states[index] = Some(CandidateState::Refused);
                    last = Some(IdeviceError::InternalError(format!("TLS tunnel: {addr}: {e}")));
                    index += 1;
                    continue;
                }
                DialOutcome::TimedOut => {
                    states[index] = Some(CandidateState::TimedOut);
                    last = Some(IdeviceError::InternalError(format!(
                        "TLS tunnel: {addr}: no answer and no refusal"
                    )));
                    index += 1;
                    continue;
                }
                DialOutcome::Failed(e) => {
                    states[index] =
                        Some(CandidateState::Failed(format!("failed ({})", e.kind_str())));
                    last = Some(IdeviceError::InternalError(format!("TLS tunnel: {addr}: {e}")));
                    index += 1;
                    continue;
                }
            };

            // RSD answered here and so did the tunnel port, so whatever goes
            // wrong next is not the route in front of the device.
            if matches!(source, HostSource::RsdPeer) {
                rsd_peer_connected = true;
            }
            // Worth remembering even if the handshake then fails: it is the
            // only host the next run has any evidence for, and the cache only
            // decides what order the candidates are tried in.
            if let Ok(mut cached) = CACHED_TUNNEL_HOST.lock() {
                *cached = Some(*host);
            }

            handshakes += 1;
            match connect_tls_psk_tunnel_native(stream, rpc.encryption_key()).await {
                Ok(tunnel) => {
                    info!(
                        "tunnel dial: TLS-PSK + CDTunnel handshake succeeded over {addr} — \
                         host {host} ({}) is the one that works",
                        source.label()
                    );
                    return adapter_over_tunnel(tunnel).await;
                }
                Err(e) => {
                    states[index] = Some(CandidateState::HandshakeFailed);
                    warn!(
                        "tunnel dial: {addr} accepted the connection but the TLS-PSK/CDTunnel \
                         handshake failed: {e:?}"
                    );
                    last = Some(e);
                    if handshakes >= DIAL_MAX_HANDSHAKES {
                        warn!(
                            "tunnel dial: {handshakes} handshake(s) rejected — not asking the \
                             device for another listener"
                        );
                        break 'sweep;
                    }
                    // That connection consumed the listener, so anything
                    // further needs the device to open a fresh one — and a
                    // fresh one is also the remedy if the last one had gone
                    // stale. So this host is dialled again immediately, on the
                    // new port, instead of being written off: it is the only
                    // candidate known to reach a listener at all, and the
                    // replacement is at its youngest right now.
                    match rpc.create_tcp_listener().await {
                        Ok(port) => {
                            tunnel_port = port;
                            info!(
                                "tunnel dial: asked the device for a replacement listener — \
                                 now on port {port}; dialling {host} again straight away"
                            );
                        }
                        Err(e) => return Err(TunnelFailure::other(e)),
                    }
                    // Deliberately not advancing: same host, new listener.
                    continue;
                }
            }
        }

        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() || round == DIAL_MAX_ROUNDS {
            break;
        }
        tokio::time::sleep(DIAL_ROUND_DELAY.min(left)).await;
    }

    let tried = states.iter().filter(|s| s.is_some()).count();
    let refused = states
        .iter()
        .filter(|s| matches!(s, Some(CandidateState::Refused)))
        .count();
    let timed_out = states
        .iter()
        .filter(|s| matches!(s, Some(CandidateState::TimedOut)))
        .count();
    let tls_failures = states
        .iter()
        .filter(|s| matches!(s, Some(CandidateState::HandshakeFailed)))
        .count();
    let summary = candidates
        .iter()
        .zip(states.iter())
        .filter_map(|((host, _), state)| state.as_ref().map(|s| format!("{host} {}", s.describe())))
        .collect::<Vec<_>>()
        .join(", ");

    // Order matters, and not the obvious way. Reaching a listener looks like
    // the most specific signal, but a *fallback* host reaching one did so over
    // a different interface than the user's route, so it says nothing about why
    // that route failed. When the tunnel port was unreachable on the same host
    // RSD answered on, that is the diagnosis, and it outranks anything a
    // fallback went on to do — otherwise the user is told to re-pair when their
    // VPN is filtering, and the PIN dance cannot possibly help.
    let kind = if rsd_peer_tried && !rsd_peer_connected {
        TunnelFailureKind::TunnelFailureHostsRefused
    } else if tls_failures > 0 {
        TunnelFailureKind::TunnelFailureTlsHandshake
    } else if tried > 0 && refused == tried {
        TunnelFailureKind::TunnelFailureHostsRefused
    } else if timed_out > 0 {
        TunnelFailureKind::TunnelFailureTimeout
    } else {
        TunnelFailureKind::TunnelFailureOther
    };
    warn!(
        "tunnel dial: no candidate host completed a tunnel on port {tunnel_port} after {:.1}s — \
         {tried} tried, {refused} refused, {timed_out} timed out, \
         {tls_failures} failed the TLS handshake [{summary}]",
        started.elapsed().as_secs_f64()
    );

    let last = last.unwrap_or_else(|| {
        IdeviceError::InternalError(format!(
            "TLS tunnel: no candidate host was reached on port {tunnel_port}"
        ))
    });
    Err(TunnelFailure::new(
        kind,
        IdeviceError::InternalError(format!(
            "TLS tunnel: none of {tried} candidate host(s) answered on port {tunnel_port} \
             [{summary}]; last error: {last:?}"
        )),
    ))
}

/// `io::ErrorKind` as a short word for the outcome summary.
trait ErrorKindStr {
    fn kind_str(&self) -> String;
}

impl ErrorKindStr for std::io::Error {
    fn kind_str(&self) -> String {
        match self.raw_os_error() {
            Some(errno) => format!("{:?}, os error {errno}", self.kind()),
            None => format!("{:?}", self.kind()),
        }
    }
}

pub async fn tunnel_create_remotexpc_multihost_async(
    socket_addr: SocketAddr,
    host: &str,
    rpf: &mut idevice::remote_pairing::RpPairingFile,
    extras: &[IpAddr],
) -> Result<(TcpAdapterHandle, RsdHandshake), TunnelFailure> {
    // RSD handshake to discover tunnel service
    let rsd_stream = tokio::net::TcpStream::connect(socket_addr)
        .await
        .map_err(|e| {
            TunnelFailure::new(
                TunnelFailureKind::TunnelFailureRsdUnreachable,
                IdeviceError::InternalError(format!("RSD connect {socket_addr}: {e}")),
            )
        })?;
    let rsd_handshake = RsdHandshake::new(rsd_stream)
        .await
        .map_err(|e| {
            TunnelFailure::new(
                TunnelFailureKind::TunnelFailureOther,
                e,
            )
        })?;

    let ts = rsd_handshake
        .services
        .get("com.apple.internal.dt.coredevice.untrusted.tunnelservice")
        .ok_or_else(|| {
            TunnelFailure::new(
                TunnelFailureKind::TunnelFailureOther,
                IdeviceError::ServiceNotFound,
            )
        })?;

    // Connect to tunnel service via RemoteXPC
    let ts_addr = std::net::SocketAddr::new(socket_addr.ip(), ts.port);
    let ts_stream = tokio::net::TcpStream::connect(ts_addr)
        .await
        .map_err(|e| {
            TunnelFailure::new(
                TunnelFailureKind::TunnelFailureOther,
                IdeviceError::InternalError(format!("tunnel service connect {ts_addr}: {e}")),
            )
        })?;
    let mut conn = RemoteXpcClient::new(ts_stream)
        .await
        .map_err(TunnelFailure::other)?;
    conn.do_handshake()
        .await
        .map_err(TunnelFailure::other)?;
    let _ = conn.recv_root()
        .await
        .map_err(TunnelFailure::other)?;

    // RPPairing over RemoteXPC
    let mut rpc = RemotePairingClient::new(conn, host);
    rpc.connect(rpf, async || "000000".to_string())
        .await
        .map_err(|e| {
            TunnelFailure::new(TunnelFailureKind::TunnelFailurePairVerify, e)
        })?;

    finish_tunnel(&mut rpc, socket_addr, extras).await
}

pub async fn tunnel_create_rppairing_multihost_async(
    socket_addr: SocketAddr,
    host: &str,
    rpf: &mut idevice::remote_pairing::RpPairingFile,
    extras: &[IpAddr],
) -> Result<(TcpAdapterHandle, RsdHandshake), TunnelFailure> {
    info!("tunnel dial: opening the RPPairing connection to {socket_addr}");
    let stream = TcpStream::connect(socket_addr).await.map_err(|e| {
        warn!(
            "tunnel dial: RPPairing connect to {socket_addr} failed: {e} (kind {:?}, os error {:?})",
            e.kind(),
            e.raw_os_error()
        );
        TunnelFailure::new(
            TunnelFailureKind::TunnelFailureRsdUnreachable,
            IdeviceError::InternalError(format!("connect: {e}")),
        )
    })?;
    let conn = RpPairingSocket::new(stream);

    let mut rpc = RemotePairingClient::new(conn, host);
    rpc.connect(rpf, async || "000000".to_string())
        .await
        .map_err(|e| {
            warn!("tunnel dial: pair-verify against {socket_addr} failed: {e:?}");
            TunnelFailure::new(TunnelFailureKind::TunnelFailurePairVerify, e)
        })?;

    finish_tunnel(&mut rpc, socket_addr, extras).await
}



// Exact synchronous bridge behavior from idevice-ffi/src/lib.rs, using a
// standard-library lazy cell rather than introducing its once_cell dependency.
pub(crate) fn run_sync_local<F, R>(fut: F) -> R
where
    F: std::future::Future<Output = R>,
    R: 'static,
{
    static LOCAL_RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    let runtime = LOCAL_RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .expect("pairing runtime initialization failed")
    });
    if tokio::runtime::Handle::try_current().is_ok() {
        tokio::task::block_in_place(|| runtime.block_on(fut))
    } else {
        runtime.block_on(fut)
    }
}

#[cfg(test)]
mod minimal_tests {
    use super::*;
    #[test]
    fn synchronous_bridge_returns_result() {
        assert_eq!(run_sync_local(async { 42 }),42);
    }
    #[tokio::test(flavor="multi_thread",worker_threads=2)]
    async fn bridge_preserves_nested_multithread_runtime_behavior() {
        assert_eq!(run_sync_local(async { 17 }),17);
    }
    #[test]
    fn candidate_dedup_and_fallbacks_preserved() {
        let remote: IpAddr = "10.7.0.1".parse().unwrap();
        let extra: IpAddr = "192.168.1.4".parse().unwrap();
        let candidates=tunnel_host_candidates(remote,&[remote,extra,extra]);
        assert!(candidates.iter().any(|(ip,_)|*ip==remote));
        assert_eq!(candidates.iter().filter(|(ip,_)|*ip==extra).count(),1);
    }
}
