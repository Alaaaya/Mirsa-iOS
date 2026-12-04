//! Device connection helpers only. No exploit implementation.
use std::ffi::{c_char, c_void, CString};


use idevice::afc::opcode::AfcFopenMode;
use idevice::afc::AfcClient;
use idevice::pairing_file::PairingFile;
use idevice::provider::{IdeviceProvider, TcpProvider};
use idevice::remote_pairing::RpPairingFile;
use idevice::services::installation_proxy::InstallationProxyClient;
use idevice::services::lockdown::LockdownClient;
use idevice::{Idevice, IdeviceService, ReadWrite};





// ---------------------------------------------------------------------------
/// RSD port exposed by the loopback VPN tunnel (LocalDevVPN default).
const RSD_PORT: u16 = 49152;

// ---------------------------------------------------------------------------
// FFI log callback

#[allow(non_camel_case_types)]
pub type ALLogCallback = Option<extern "C" fn(ctx: *mut c_void, msg: *const c_char)>;

pub(crate) struct Logger {
    pub(crate) cb: ALLogCallback,
    pub(crate) ctx: *mut c_void,
}
unsafe impl Send for Logger {}
unsafe impl Sync for Logger {}

impl Logger {
    pub(crate) fn log(&self, msg: impl AsRef<str>) {
        let s = msg.as_ref();
        tracing::info!("{s}");
        if let Some(cb) = self.cb {
            if let Ok(c) = CString::new(s) {
                cb(self.ctx, c.as_ptr());
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Tunnel & Device Connection Helper (Supports both RSD and Lockdown)
// ---------------------------------------------------------------------------

pub(crate) enum AppDeviceTunnel {
    Rsd {
        adapter: idevice::tcp::handle::AdapterHandle,
        handshake: idevice::services::rsd::RsdHandshake,
    },
    Lockdown {
        provider: TcpProvider,
        pairing_file: PairingFile,
        legacy: bool,
    },
}

impl AppDeviceTunnel {
    async fn connect_afc(&mut self, logger: &Logger) -> Result<AfcClient, String> {
        match self {
            AppDeviceTunnel::Rsd { adapter, handshake } => {
                handshake
                    .connect::<AfcClient>(adapter)
                    .await
                    .map_err(|e| format!("AFC connect over RSD failed: {e:?}"))
            }
            AppDeviceTunnel::Lockdown { provider, pairing_file, legacy } => {
                let stream = connect_service_lockdown(provider, pairing_file, *legacy, "com.apple.afc", logger).await?;
                let idevice = Idevice::new(stream, "Airlift");
                Ok(AfcClient::new(idevice))
            }
        }
    }

    pub(crate) async fn connect_installation_proxy(&mut self, logger: &Logger) -> Result<InstallationProxyClient, String> {
        match self {
            AppDeviceTunnel::Rsd { adapter, handshake } => {
                handshake
                    .connect::<InstallationProxyClient>(adapter)
                    .await
                    .map_err(|e| format!("InstallationProxy connect over RSD failed: {e:?}"))
            }
            AppDeviceTunnel::Lockdown { provider, pairing_file, legacy } => {
                let stream = connect_service_lockdown(provider, pairing_file, *legacy, "com.apple.mobile.installation_proxy", logger).await?;
                let idevice = Idevice::new(stream, "Airlift");
                Ok(InstallationProxyClient::new(idevice))
            }
        }
    }

    async fn connect_service(&mut self, service_base: &str, logger: &Logger) -> Result<Box<dyn ReadWrite>, String> {
        match self {
            AppDeviceTunnel::Rsd { adapter, handshake } => {
                connect_service_rsd(adapter, handshake, service_base, logger).await
            }
            AppDeviceTunnel::Lockdown { provider, pairing_file, legacy } => {
                connect_service_lockdown(provider, pairing_file, *legacy, service_base, logger).await
            }
        }
    }
}

async fn connect_service_lockdown(
    provider: &TcpProvider,
    pairing_file: &PairingFile,
    legacy: bool,
    service_name: &str,
    logger: &Logger,
) -> Result<Box<dyn ReadWrite>, String> {
    logger.log(format!("airlift: starting '{service_name}' via Lockdown..."));
    let mut lockdown = LockdownClient::connect(provider)
        .await
        .map_err(|e| format!("Lockdown connect failed: {e:?}"))?;

    let _ = lockdown
        .start_session(pairing_file)
        .await
        .map_err(|e| format!("Lockdown start_session failed: {e:?}"))?;

    let (port, ssl) = lockdown
        .start_service(service_name)
        .await
        .map_err(|e| format!("Lockdown start_service('{service_name}') failed: {e:?}"))?;

    logger.log(format!("airlift: '{service_name}' started on port {port} (ssl={ssl})"));
    let mut idevice = provider
        .connect(port)
        .await
        .map_err(|e| format!("Connect to service port {port} failed: {e:?}"))?;

    if ssl {
        idevice
            .start_session(pairing_file, legacy)
            .await
            .map_err(|e| format!("Service TLS session failed: {e:?}"))?;
    }

    idevice
        .get_socket()
        .ok_or_else(|| "Failed to get socket from idevice".to_string())
}

static TARGET_HOST: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);
static EXTRA_TARGET_HOSTS: std::sync::Mutex<Vec<String>> = std::sync::Mutex::new(Vec::new());

#[derive(Clone, Debug)]
pub enum CachedRouteMode {
    RsdRawRpPairing,
    RsdRemoteXpc,
    Lockdown,
}

#[derive(Clone, Debug)]
pub struct CachedRoute {
    pub host: String,
    pub mode: CachedRouteMode,
}

static LAST_WORKING_ROUTE: std::sync::Mutex<Option<CachedRoute>> = std::sync::Mutex::new(None);

pub fn set_last_working_route(route: CachedRoute) {
    if let Ok(mut lock) = LAST_WORKING_ROUTE.lock() {
        *lock = Some(route);
    }
}

pub fn get_last_working_route() -> Option<CachedRoute> {
    LAST_WORKING_ROUTE.lock().ok().and_then(|g| g.clone())
}

pub fn clear_last_working_route() {
    if let Ok(mut lock) = LAST_WORKING_ROUTE.lock() {
        *lock = None;
    }
}

pub fn set_target_host(host: Option<String>) {
    if let Ok(mut lock) = TARGET_HOST.lock() {
        if *lock != host { clear_last_working_route(); }
        *lock = host;
    }
}

pub fn set_target_hosts(hosts: Vec<String>) {
    if let Ok(mut lock) = EXTRA_TARGET_HOSTS.lock() {
        *lock = hosts;
    }
}

pub fn clear_target_hosts() {
    if let Ok(mut lock) = TARGET_HOST.lock() {
        *lock = None;
    }
    if let Ok(mut lock) = EXTRA_TARGET_HOSTS.lock() {
        lock.clear();
    }
    clear_last_working_route();
}

fn resolve_target_hosts() -> Vec<String> {
    let preferred = TARGET_HOST.lock().ok().and_then(|h| h.clone());
    // Extra interface addresses are handshake listener hints, not device targets.
    // In particular the VPN interface address must never replace the device.
    crate::connection_route::candidates(preferred.as_deref())
}

async fn try_lockdown(
    target_ips: &[String],
    pf: &PairingFile,
    logger: &Logger,
    last_err: &mut String,
) -> Option<AppDeviceTunnel> {
    logger.log("airlift: attempting Lockdown connection on port 62078...");
    for ip_str in target_ips {
        let Ok(ip) = ip_str.parse::<std::net::Ipv4Addr>() else { continue };
        if ip.is_loopback() { continue; }

        let provider = TcpProvider {
            addr: std::net::IpAddr::V4(ip),
            scope_id: None,
            pairing_file: pf.clone(),
            label: "Airlift".to_string(),
        };

        logger.log(format!("airlift: connecting to lockdownd on {ip_str}:62078..."));
        match tokio::time::timeout(std::time::Duration::from_millis(800), LockdownClient::connect(&provider)).await {
            Ok(Ok(mut lockdown)) => {
                match lockdown.start_session(pf).await {
                    Ok(legacy) => {
                        logger.log(format!("airlift: connected to lockdownd on {ip_str}:62078 with TLS session (legacy={legacy})!"));
                        set_last_working_route(CachedRoute {
                            host: ip_str.clone(),
                            mode: CachedRouteMode::Lockdown,
                        });
                        return Some(AppDeviceTunnel::Lockdown {
                            provider,
                            pairing_file: pf.clone(),
                            legacy,
                        });
                    }
                    Err(e) => {
                        let err_msg = format!("lockdownd start_session on {ip_str}:62078 failed: {e:?}");
                        logger.log(format!("airlift: {err_msg}"));
                        *last_err = err_msg;
                    }
                }
            }
            Ok(Err(e)) => {
                let err_msg = format!("connect to lockdownd on {ip_str}:62078 failed: {e:?}");
                logger.log(format!("airlift: {err_msg}"));
                *last_err = err_msg;
            }
            Err(_) => {
                let err_msg = format!("connect to lockdownd on {ip_str}:62078 timed out");
                logger.log(format!("airlift: {err_msg}"));
                *last_err = err_msg;
            }
        }
    }
    None
}

async fn try_rsd(
    target_ips: &[String],
    mut rpf: RpPairingFile,
    logger: &Logger,
    last_err: &mut String,
) -> Option<AppDeviceTunnel> {
    logger.log("airlift: attempting RSD tunnel on port 49152...");
    let listener_hosts = EXTRA_TARGET_HOSTS.lock().map(|h| h.clone()).unwrap_or_default();
    let extra_hosts: Vec<std::net::IpAddr> = listener_hosts
        .iter()
        .filter_map(|s| s.parse::<std::net::IpAddr>().ok())
        .filter(|ip| !ip.is_loopback())
        .collect();

    for ip_str in target_ips {
        let Ok(ip) = ip_str.parse::<std::net::Ipv4Addr>() else { continue };
        if ip.is_loopback() { continue; }
        let socket_addr = std::net::SocketAddr::new(std::net::IpAddr::V4(ip), RSD_PORT);

        logger.log(format!("airlift: trying RSD tunnel on {ip_str}:{RSD_PORT} via RemoteXPC..."));
        match tokio::time::timeout(
            crate::connection_route::ATTEMPT_LIMIT,
            idevice_ffi::tunnel_provider::tunnel_create_remotexpc_multihost_async(
                socket_addr,
                "Airlift",
                &mut rpf,
                &extra_hosts,
            ),
        ).await {
            Ok(Ok((adapter, handshake))) => {
                logger.log(format!("airlift: tunnel connected successfully on {ip_str}:{RSD_PORT} via RemoteXPC!"));
                set_last_working_route(CachedRoute {
                    host: ip_str.clone(),
                    mode: CachedRouteMode::RsdRemoteXpc,
                });
                return Some(AppDeviceTunnel::Rsd { adapter, handshake });
            }
            Ok(Err(failure)) => {
                let err_msg = format!("{ip_str}:{RSD_PORT}: {:?} ({:?})", failure.error, failure.kind);
                logger.log(format!("airlift: RemoteXPC on {ip_str}:{RSD_PORT} failed: {err_msg}"));
                *last_err = err_msg;

                if failure.kind != idevice_ffi::tunnel_provider::TunnelFailureKind::TunnelFailureRsdUnreachable {
                    logger.log(format!("airlift: fallback trying raw RPPairing on {ip_str}:{RSD_PORT}..."));
                    match tokio::time::timeout(
                        crate::connection_route::ATTEMPT_LIMIT,
                        idevice_ffi::tunnel_provider::tunnel_create_rppairing_multihost_async(
                            socket_addr,
                            "Airlift",
                            &mut rpf,
                            &extra_hosts,
                        ),
                    ).await {
                        Ok(Ok((adapter, handshake))) => {
                            logger.log(format!("airlift: tunnel connected successfully on {ip_str}:{RSD_PORT} via raw RPPairing!"));
                            set_last_working_route(CachedRoute {
                                host: ip_str.clone(),
                                mode: CachedRouteMode::RsdRawRpPairing,
                            });
                            return Some(AppDeviceTunnel::Rsd { adapter, handshake });
                        }
                        Ok(Err(raw_failure)) => {
                            let is_pair_verify = raw_failure.kind == idevice_ffi::tunnel_provider::TunnelFailureKind::TunnelFailurePairVerify;
                            let extra_hint = if is_pair_verify {
                                " (iPhone rejected pairing keys — re-pair in Settings › Privacy & Security › Developer Mode)"
                            } else {
                                ""
                            };
                            logger.log(format!("airlift: raw RPPairing on {ip_str}:{RSD_PORT} failed: {:?}{extra_hint}", raw_failure.kind));
                            *last_err = format!("{ip_str}:{RSD_PORT}: {:?}{extra_hint}", raw_failure.kind);
                        }
                        Err(_) => {
                            let err_msg = format!("{ip_str}:{RSD_PORT}: raw RPPairing timed out after 6s");
                            logger.log(format!("airlift: {err_msg}"));
                            *last_err = err_msg;
                        }
                    }
                }
            }
            Err(_) => {
                let err_msg = format!("{ip_str}:{RSD_PORT}: RemoteXPC timed out after 6s");
                logger.log(format!("airlift: {err_msg}"));
                *last_err = err_msg;
            }
        }
    }
    None
}

pub(crate) async fn connect_tunnel(pairing_bytes: &[u8], logger: &Logger) -> Result<AppDeviceTunnel, String> {
    // Covers cache probe, both authenticated protocols and every candidate.
    // Dropping this future cancels all in-flight probes; never spawn detached dials.
    match crate::connection_route::bounded(crate::connection_route::TOTAL_LIMIT,
                              connect_tunnel_inner(pairing_bytes, logger)).await {
        Ok(result) => result,
        Err(_) => {
            clear_last_working_route();
            Err(crate::connection_failure::diagnostic("connect", "overall timeout"))
        }
    }
}

async fn connect_tunnel_inner(pairing_bytes: &[u8], logger: &Logger) -> Result<AppDeviceTunnel, String> {
    if pairing_bytes.len() > 1024 * 1024 { return Err("Pairing file too large".into()); }
    let mut last_error = String::new();
    let target_ips = resolve_target_hosts();

    let parsed_lockdown = PairingFile::from_bytes(pairing_bytes).ok();
    let parsed_rp = RpPairingFile::from_bytes(pairing_bytes).ok();

    if parsed_lockdown.is_none() && parsed_rp.is_none() {
        return Err(crate::connection_failure::diagnostic("pairing", "invalid pairing"));
    }

    // 0. Fast-path: Check cached working route from previous operation
    if let Some(cached) = get_last_working_route() {
        if target_ips.first() == Some(&cached.host) {
        if let Ok(ip) = cached.host.parse::<std::net::Ipv4Addr>() {
            let socket_addr = std::net::SocketAddr::new(std::net::IpAddr::V4(ip), RSD_PORT);
            let extra_hosts: Vec<std::net::IpAddr> = vec![std::net::IpAddr::V4(ip)];
            match cached.mode {
                CachedRouteMode::RsdRawRpPairing => {
                    if let Some(mut rpf) = RpPairingFile::from_bytes(pairing_bytes).ok() {
                        logger.log(format!("airlift: fast-reconnecting to RSD on {}:{RSD_PORT} (raw RPPairing)...", cached.host));
                        if let Ok(Ok((adapter, handshake))) = tokio::time::timeout(
                            crate::connection_route::ATTEMPT_LIMIT,
                            idevice_ffi::tunnel_provider::tunnel_create_rppairing_multihost_async(
                                socket_addr,
                                "Airlift",
                                &mut rpf,
                                &extra_hosts,
                            ),
                        ).await {
                            logger.log(format!("airlift: tunnel connected via cached route on {}:{RSD_PORT} ✅", cached.host));
                            return Ok(AppDeviceTunnel::Rsd { adapter, handshake });
                        }
                    }
                }
                CachedRouteMode::RsdRemoteXpc => {
                    if let Some(mut rpf) = RpPairingFile::from_bytes(pairing_bytes).ok() {
                        logger.log(format!("airlift: fast-reconnecting to RSD on {}:{RSD_PORT} (RemoteXPC)...", cached.host));
                        if let Ok(Ok((adapter, handshake))) = tokio::time::timeout(
                            crate::connection_route::ATTEMPT_LIMIT,
                            idevice_ffi::tunnel_provider::tunnel_create_remotexpc_multihost_async(
                                socket_addr,
                                "Airlift",
                                &mut rpf,
                                &extra_hosts,
                            ),
                        ).await {
                            logger.log(format!("airlift: tunnel connected via cached route on {}:{RSD_PORT} ✅", cached.host));
                            return Ok(AppDeviceTunnel::Rsd { adapter, handshake });
                        }
                    }
                }
                CachedRouteMode::Lockdown => {
                    if let Some(pf) = &parsed_lockdown {
                        let provider = TcpProvider {
                            addr: std::net::IpAddr::V4(ip),
                            scope_id: None,
                            pairing_file: pf.clone(),
                            label: "Airlift".to_string(),
                        };
                        logger.log(format!("airlift: fast-reconnecting to Lockdown on {}:62078...", cached.host));
                        if let Ok(Ok(mut lockdown)) = tokio::time::timeout(
                            std::time::Duration::from_millis(1500),
                            LockdownClient::connect(&provider),
                        ).await {
                            if let Ok(legacy) = lockdown.start_session(pf).await {
                                logger.log(format!("airlift: connected via cached Lockdown route on {}:62078 ✅", cached.host));
                                return Ok(AppDeviceTunnel::Lockdown {
                                    provider,
                                    pairing_file: pf.clone(),
                                    legacy,
                                });
                            }
                        }
                    }
                }
            }
            logger.log("airlift: cached route failed, re-probing routes...");
            clear_last_working_route();
        }
        } else {
            clear_last_working_route();
        }
    }

    // 1. If Remote Pairing credentials exist, RSD is the primary modern protocol on iOS 17+.
    // Prioritize RSD FIRST to avoid wasted timeouts on lockdown port 62078.
    if let Some(rpf) = parsed_rp {
        if let Some(tunnel) = try_rsd(&target_ips, rpf, logger, &mut last_error).await {
            return Ok(tunnel);
        }
        logger.log("airlift: RSD route did not establish, checking Lockdown route...");
    }

    // 2. If RSD was not available or failed, try Lockdown route
    if let Some(pf) = &parsed_lockdown {
        if let Some(tunnel) = try_lockdown(&target_ips, pf, logger, &mut last_error).await {
            return Ok(tunnel);
        }
    }

    Err(crate::connection_failure::diagnostic("connect", &last_error))
}
