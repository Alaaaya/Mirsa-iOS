use crate::{emit, err, private::State, Result};
use idevice::remote_pairing::{
    PairableHost, PairableHostInfo, RemotePairingClient, RpPairingFile, RpPairingSocket,
    connect_tls_psk_tunnel_native,
};
use idevice::{rsd::RsdHandshake, tcp};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::future::Future;
use std::io::Write;
use std::net::{IpAddr, Ipv4Addr};
use std::process::Stdio;
use std::time::Duration;
use tokio::net::{TcpListener, TcpStream};

const DEVICE: Ipv4Addr = Ipv4Addr::new(10, 7, 0, 1);
const HOST: &str = "Mirsa local";
const TYPE: &str = "_remotepairing-pairable-host._tcp";
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct SavedPair {
    schema: u32,
    record_plist: Vec<u8>,
    host_alt_irk: [u8; 16],
}
pub struct Connection {
    _handle: tcp::handle::AdapterHandle,
    pub handshake: RsdHandshake,
    // Retain the protocol control channel for the duration of the operation.
    // No background keep-alive, dummy media, silent audio or suspension bypass.
    _control: RemotePairingClient<RpPairingSocket<TcpStream>>,
}
async fn bounded<T, E>(work: impl Future<Output = std::result::Result<T, E>>,
    code: &'static str, message: &'static str) -> Result<T>
{
    tokio::time::timeout(Duration::from_secs(30), work).await
        .map_err(|_| err(code, message))?.map_err(|_| err(code, message))
}
fn parse_record(bytes: &[u8]) -> Result<RpPairingFile> {
    let record = RpPairingFile::from_bytes(bytes)
        .map_err(|_| err("PAIRING_PARSE", "Expected a RemotePairing plist, not a legacy lockdown record."))?;
    if record.identifier.is_empty() || record.identifier.len() > 256 ||
        record.identifier.chars().any(char::is_control) ||
        record.e_private_key.verifying_key() != record.e_public_key ||
        record.alt_irk.as_ref().is_some_and(|irk| irk.len() != 16)
    {
        return Err(err("PAIRING_KEYS", "Pairing identity, public/private keys or optional identity key are inconsistent."));
    }
    Ok(record)
}
pub fn import(state: &State, path: &std::path::Path) -> Result<()> {
    let bytes = crate::private::read_secret(path)?;
    let record = parse_record(&bytes)?;
    let data = serde_json::to_vec(&SavedPair {
        schema: 1, record_plist: record.to_bytes(), host_alt_irk: [0;16],
    }).map_err(|_| err("PAIR_SERIALIZE", "Cannot serialize private pairing record."))?;
    state.save_pair(&data)?;
    emit(json!({"ok":true,"stage":"pairing_imported","device_connection_tested":false,"installed":false}));
    Ok(())
}
pub async fn connect(state: &State, port: u16) -> Result<Connection> {
    let bytes = state.read_pair()?;
    let saved: SavedPair = serde_json::from_slice(&bytes)
        .map_err(|_| err("PAIRING_PARSE", "Private pairing record has an unsupported format."))?;
    if saved.schema != 1 {
        return Err(err("PAIRING_SCHEMA", "Unsupported private pairing schema."));
    }
    let mut record = parse_record(&saved.record_plist)?;
    let stream = bounded(TcpStream::connect((DEVICE, port)), "VPN_UNREACHABLE",
        "Cannot connect through LocalDevVPN at 10.7.0.1. Check VPN and the actual RemotePairing port.").await?;
    let mut control = RemotePairingClient::new(RpPairingSocket::new(stream), HOST);
    bounded(control.attempt_pair_verify(), "PAIR_VERIFY_HANDSHAKE",
        "RemotePairing handshake failed. No new pairing was attempted.").await?;
    bounded(control.validate_pairing(&mut record), "PAIR_VERIFY_FAILED",
        "Saved pairing is not accepted by this device. No fallback trust or new pairing was attempted.").await?;
    let tunnel_port = bounded(control.create_tcp_listener(), "TUNNEL_LISTENER",
        "Device did not provide a tunnel listener.").await?;
    if tunnel_port == 0 {
        return Err(err("TUNNEL_PORT", "Device returned an invalid tunnel port."));
    }
    let wire = bounded(TcpStream::connect((DEVICE, tunnel_port)), "TUNNEL_CONNECT",
        "LocalDevVPN cannot reach the device-provided tunnel port. This routing needs an on-device test.").await?;
    let tunnel = bounded(connect_tls_psk_tunnel_native(wire, control.encryption_key()), "TUNNEL_TLS",
        "Authenticated RemotePairing TLS tunnel could not be established.").await?;
    let client: IpAddr = tunnel.info.client_address.parse()
        .map_err(|_| err("TUNNEL_ADDRESS", "Device supplied an invalid tunnel client address."))?;
    let server: IpAddr = tunnel.info.server_address.parse()
        .map_err(|_| err("TUNNEL_ADDRESS", "Device supplied an invalid tunnel server address."))?;
    let rsd_port = tunnel.info.server_rsd_port;
    let adapter = tcp::adapter::Adapter::new(Box::new(tunnel.into_inner()), client, server);
    let mut handle = adapter.to_async_handle();
    let rsd_stream = bounded(handle.connect(rsd_port), "RSD_CONNECT",
        "Cannot connect to Remote Service Discovery through the authenticated tunnel.").await?;
    let handshake = bounded(RsdHandshake::new(rsd_stream), "RSD_HANDSHAKE",
        "Remote Service Discovery handshake failed.").await?;
    Ok(Connection { _handle: handle, handshake, _control: control })
}
fn registration_id(value: &Value) -> Option<String> {
    if value.get("ok")?.as_bool()? != true { return None; }
    let id = value.get("data")?.get("id")?;
    let id = match id {
        Value::String(s) => s.clone(),
        Value::Number(n) if n.is_u64() => n.to_string(),
        _ => return None,
    };
    if id.is_empty() || id.len() > 128 || !id.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_') {
        return None;
    }
    Some(id)
}
struct Advertisement { id: String, stopped: bool }
impl Advertisement {
    async fn start(port: u16, info: &PairableHostInfo, identifier: &str) -> Result<Self> {
        let mut cmd = tokio::process::Command::new("minis-bonjour");
        cmd.arg("advertise").arg(TYPE).arg(identifier).arg(port.to_string())
            .stdin(Stdio::null()).kill_on_drop(true);
        for (key, value) in info.mdns_txt_records(identifier) { cmd.arg(format!("{key}={value}")); }
        let output = tokio::time::timeout(Duration::from_secs(10), cmd.output()).await
            .map_err(|_| err("BONJOUR_TIMEOUT", "minis-bonjour did not respond."))?
            .map_err(|_| err("BONJOUR_MISSING", "minis-bonjour is unavailable. Run inside supported Open Minis."))?;
        if !output.status.success() {
            return Err(err("BONJOUR_FAILED", "minis-bonjour could not advertise a local pairing host."));
        }
        let value: Value = serde_json::from_slice(&output.stdout)
            .map_err(|_| err("BONJOUR_FORMAT", "Unsupported minis-bonjour JSON response. Inspect registrations manually."))?;
        let id = registration_id(&value)
            .ok_or_else(|| err("BONJOUR_FORMAT", "Unsupported minis-bonjour registration id. Inspect registrations manually."))?;
        Ok(Self { id, stopped: false })
    }
    async fn stop(&mut self) -> Result<()> {
        let result = tokio::time::timeout(Duration::from_secs(10),
            tokio::process::Command::new("minis-bonjour").arg("stop").arg(&self.id)
                .stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null())
                .kill_on_drop(true).status()).await;
        if matches!(result, Ok(Ok(status)) if status.success()) {
            self.stopped = true;
            Ok(())
        } else {
            Err(err("BONJOUR_CLEANUP", "Could not confirm pairing advertisement stopped. Use minis-bonjour list and stop it manually."))
        }
    }
}
impl Drop for Advertisement {
    fn drop(&mut self) {
        if !self.stopped {
            // Best effort only for abrupt cancellation. Normal paths explicitly await stop().
            let _ = std::process::Command::new("minis-bonjour").arg("stop").arg(&self.id)
                .stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn();
        }
    }
}
pub async fn pair(state: &State, timeout: Duration) -> Result<()> {
    if state.pair_exists() {
        return Err(err("PAIRING_EXISTS", "A pairing record already exists. It will not be replaced."));
    }
    // Pairing PINs go only to the controlling terminal, never to JSON output.
    let mut terminal = std::fs::OpenOptions::new().read(true).write(true).open("/dev/tty")
        .map_err(|_| err("TTY_REQUIRED", "Interactive local terminal required to display the private pairing PIN."))?;
    writeln!(terminal, "Experimental first pairing. No keep-alive workaround is used. Switching to Settings may suspend Open Minis and prevent pairing. A supported native background bridge has not been verified.")
        .map_err(|_| err("TTY_WRITE", "Cannot write to the local terminal."))?;
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await
        .map_err(|_| err("PAIR_LISTENER", "Cannot bind the local pairing listener."))?;
    let port = listener.local_addr().map_err(|_| err("PAIR_LISTENER", "Cannot inspect local listener."))?.port();
    let mut record = RpPairingFile::generate(HOST);
    record.identifier = uuid::Uuid::new_v4().to_string();
    let info = PairableHostInfo::generate(HOST, "Mac17,7");
    let host_alt_irk = info.alt_irk;
    let mut advertisement = Advertisement::start(port, &info, &record.identifier).await?;
    emit(json!({"ok":true,"stage":"pairing_advertised_experimental",
        "paired":false,"background_support_verified":false}));
    let operation = async {
        let (stream, _) = listener.accept().await
            .map_err(|_| err("PAIR_ACCEPT", "Could not accept device pairing connection."))?;
        let mut responder = PairableHost::new(RpPairingSocket::new_device(stream), info);
        let mut pin_displayed = false;
        responder.accept(&mut record, |pin| {
            pin_displayed = writeln!(terminal, "Enter this PIN on this iPhone in Settings\n{pin}").is_ok();
            std::future::ready(())
        }).await.map_err(|_| err("PAIR_PROTOCOL", "Device-initiated pairing failed. Nothing was saved."))?;
        if !pin_displayed {
            return Err(err("TTY_WRITE", "PIN could not be displayed locally. Nothing was saved."));
        }
        let bytes = serde_json::to_vec(&SavedPair { schema: 1, record_plist: record.to_bytes(), host_alt_irk })
            .map_err(|_| err("PAIR_SERIALIZE", "Cannot serialize pairing record."))?;
        state.save_pair(&bytes)?;
        Ok(())
    };
    let result = tokio::select! {
        result = tokio::time::timeout(timeout, operation) => result
            .map_err(|_| err("PAIR_TIMEOUT", "Pairing timed out. Open Minis may have been suspended while Settings was frontmost. No keep-alive workaround was attempted.")).and_then(|r| r),
        _ = tokio::signal::ctrl_c() => Err(err("CANCELLED", "Pairing cancelled.")),
    };
    // Always try to remove the advertisement, including on protocol failure or Ctrl-C.
    let cleanup = advertisement.stop().await;
    result?;
    cleanup?;
    emit(json!({"ok":true,"stage":"pairing_record_saved","paired":true,
        "device_connection_tested":false,"installed":false}));
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn parses_only_expected_helper_envelopes() {
        assert_eq!(registration_id(&json!({"ok":true,"data":{"id":"abc-123"}})), Some("abc-123".into()));
        assert_eq!(registration_id(&json!({"ok":true,"data":{"id":17}})), Some("17".into()));
        for bad in [json!({"ok":false,"data":{"id":1}}), json!({"ok":true,"data":{"id":"../../x"}}), json!({"id":1})] {
            assert!(registration_id(&bad).is_none());
        }
    }
    #[test]
    fn saved_record_roundtrip() {
        let s = SavedPair { schema: 1, record_plist: RpPairingFile::generate(HOST).to_bytes(), host_alt_irk: [3;16] };
        let bytes = serde_json::to_vec(&s).unwrap();
        let again: SavedPair = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(s.record_plist, again.record_plist);
        assert!(parse_record(&again.record_plist).is_ok());
    }
}
