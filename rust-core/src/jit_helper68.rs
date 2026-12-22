//! Separate-process debugger helper. Never invoke in the target host process.
use std::{ffi::{c_char, c_void}, time::{Duration, SystemTime, UNIX_EPOCH}};
use base64::Engine;
use idevice::{ReadWrite, services::{debug_proxy::{DebugProxyClient, DebugserverCommand},
    core_device::AppServiceClient}};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;
use crate::exploit::{AppDeviceTunnel, Logger};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Request {
    nonce: String,
    #[serde(rename = "hostPID")] host_pid: u32,
    #[serde(rename = "hostBundleID")] host_bundle_id: String,
    host_executable: String,
    issued_at: f64, expires_at: f64, pairing: String, target_host: String,
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Receipt {
    nonce: String,
    #[serde(rename = "hostPID")] host_pid: u32,
    #[serde(rename = "helperPID")] helper_pid: u32,
    status: &'static str,
}

fn now() -> f64 { SystemTime::now().duration_since(UNIX_EPOCH).map(|d|d.as_secs_f64()).unwrap_or(0.0) }
fn valid(r: &Request, helper: &str, helper_pid: u32, time: f64) -> bool {
    r.host_pid > 1 && helper_pid > 1 && r.host_pid != helper_pid &&
    !r.host_bundle_id.is_empty() && helper == format!("{}.jithelper", r.host_bundle_id) &&
    r.host_bundle_id.bytes().all(|b|b.is_ascii_alphanumeric() || b == b'.' || b == b'-') &&
    r.nonce.len() == 36 && r.nonce.bytes().all(|b|b.is_ascii_hexdigit() || b == b'-') &&
    r.host_executable.starts_with('/') && r.host_executable.len() <= 4096 &&
    r.issued_at.is_finite() && r.expires_at.is_finite() &&
    r.issued_at <= time + 2.0 && r.expires_at > time &&
    r.expires_at > r.issued_at && r.expires_at - r.issued_at <= 90.0 &&
    !r.pairing.is_empty() && r.pairing.len() <= 1_333_336 &&
    crate::connection_route::device_host(&r.target_host).is_some()
}
fn path(s: &str) -> Option<&str> {
    let s = s.strip_prefix("file://").unwrap_or(s);
    let s = s.strip_prefix("/private").unwrap_or(s);
    if !s.starts_with('/') || s.contains('%') || s.contains('\0') ||
        s.split('/').any(|p|p == "." || p == "..") { None } else { Some(s) }
}
/// Bound all debugger response reads, including malformed unterminated packets.
#[derive(Debug)]
struct ReadBudget<R> { inner: R, left: usize }
impl<R: ReadWrite> tokio::io::AsyncRead for ReadBudget<R> {
    fn poll_read(self: std::pin::Pin<&mut Self>, cx: &mut std::task::Context<'_>,
        output: &mut tokio::io::ReadBuf<'_>) -> std::task::Poll<std::io::Result<()>> {
        use std::task::Poll;
        let this = self.get_mut();
        if output.remaining() == 0 { return Poll::Ready(Ok(())); }
        if this.left == 0 {
            return Poll::Ready(Err(std::io::Error::new(std::io::ErrorKind::InvalidData,
                "debugger response budget exhausted")));
        }
        let mut scratch = [0u8; 4096];
        let count = output.remaining().min(this.left).min(scratch.len());
        let mut limited = tokio::io::ReadBuf::new(&mut scratch[..count]);
        match std::pin::Pin::new(&mut this.inner).poll_read(cx, &mut limited) {
            Poll::Ready(Ok(())) => {
                this.left -= limited.filled().len();
                output.put_slice(limited.filled());
                Poll::Ready(Ok(()))
            }
            other => other,
        }
    }
}
impl<R: ReadWrite> tokio::io::AsyncWrite for ReadBudget<R> {
    fn poll_write(self: std::pin::Pin<&mut Self>, cx: &mut std::task::Context<'_>, data: &[u8])
        -> std::task::Poll<std::io::Result<usize>> {
        std::pin::Pin::new(&mut self.get_mut().inner).poll_write(cx, data)
    }
    fn poll_flush(self: std::pin::Pin<&mut Self>, cx: &mut std::task::Context<'_>)
        -> std::task::Poll<std::io::Result<()>> {
        std::pin::Pin::new(&mut self.get_mut().inner).poll_flush(cx)
    }
    fn poll_shutdown(self: std::pin::Pin<&mut Self>, cx: &mut std::task::Context<'_>)
        -> std::task::Poll<std::io::Result<()>> {
        std::pin::Pin::new(&mut self.get_mut().inner).poll_shutdown(cx)
    }
}
async fn command<R: ReadWrite>(client: &mut DebugProxyClient<R>, name: String)
    -> Result<String, &'static str> {
    tokio::time::timeout(Duration::from_secs(5),
        client.send_command(DebugserverCommand::new(name, vec![]))).await
        .map_err(|_|"debugger_timeout")?.map_err(|_|"debugger_protocol_error")?
        .ok_or("debugger_empty_response")
}
async fn attach_detach<R: ReadWrite>(client: &mut DebugProxyClient<R>, pid: u32,
                                     deadline: f64) -> &'static str {
    // A disappearing extension must detach, never kill its host on disconnect.
    if command(client, "QSetDetachOnError:1".into()).await.as_deref() != Ok("OK") {
        return "safe_detach_unavailable";
    }
    if now() >= deadline { return "expired"; }
    // A lost reply can still mean the host has stopped. Always send detach.
    let attached = command(client, format!("vAttach;{pid:x}")).await;
    let stopped = attached.as_ref().is_ok_and(|r| r.len() >= 3 &&
        matches!(r.as_bytes()[0], b'T' | b'S') &&
        r.as_bytes()[1..3].iter().all(u8::is_ascii_hexdigit));
    let detached = command(client, "D".into()).await;
    if detached.as_deref() != Ok("OK") { return "detach_unconfirmed"; }
    if !stopped { return "attach_unconfirmed"; }
    if now() >= deadline { return "expired"; }
    "detached"
}
async fn run(r: &Request) -> &'static str {
    let pairing = match base64::engine::general_purpose::STANDARD.decode(&r.pairing) {
        Ok(v) if !v.is_empty() && v.len() <= 1_000_000 => Zeroizing::new(v),
        _ => return "invalid_pairing",
    };
    crate::exploit::set_target_host(Some(r.target_host.clone()));
    let logger = Logger { cb: None, ctx: std::ptr::null_mut::<c_void>() };
    let mut tunnel = match crate::exploit::connect_tunnel(&pairing, &logger).await {
        Ok(v) => v, Err(_) => return "tunnel_unavailable",
    };
    // Service readiness is a prerequisite, not implied by successful pairing.
    // Missing developer image/service fails here. No download/mount/trust bypass.
    let AppDeviceTunnel::Rsd { adapter, handshake } = &mut tunnel else {
        return "developer_services_unavailable";
    };
    let mut apps = match tokio::time::timeout(Duration::from_secs(8),
        handshake.connect::<AppServiceClient<Box<dyn ReadWrite>>>(adapter)).await {
        Ok(Ok(v)) => v, _ => return "developer_services_unavailable",
    };
    let processes = match tokio::time::timeout(Duration::from_secs(5), apps.list_processes()).await {
        Ok(Ok(v)) => v, _ => return "host_identity_unverified",
    };
    let Some(process) = processes.iter().find(|p|p.pid == r.host_pid) else {
        return "host_identity_unverified";
    };
    if process.executable_url.as_ref().and_then(|p| path(&p.relative)) != path(&r.host_executable) ||
       path(&r.host_executable).is_none() { return "host_identity_unverified"; }
    // Independently resolve the host bundle identity on the paired device.
    let mut installation = match tokio::time::timeout(Duration::from_secs(5),
        tunnel.connect_installation_proxy(&logger)).await {
        Ok(Ok(v)) => v, _ => return "host_identity_unverified",
    };
    let installed = match tokio::time::timeout(Duration::from_secs(5),
        installation.get_apps(None, Some(vec![r.host_bundle_id.clone()]))).await {
        Ok(Ok(v)) => v, _ => return "host_identity_unverified",
    };
    let Some(info) = installed.get(&r.host_bundle_id).and_then(plist::Value::as_dictionary) else {
        return "host_identity_unverified";
    };
    let Some(root) = info.get("Path").and_then(plist::Value::as_string) else {
        return "host_identity_unverified";
    };
    let Some(exe) = info.get("CFBundleExecutable").and_then(plist::Value::as_string) else {
        return "host_identity_unverified";
    };
    if exe.is_empty() || exe.contains('/') || exe == "." || exe == ".." ||
        path(&format!("{root}/{exe}")) != path(&r.host_executable) {
        return "host_identity_unverified";
    }
    let AppDeviceTunnel::Rsd { adapter, handshake } = &mut tunnel else {
        return "developer_services_unavailable";
    };
    let debug = match tokio::time::timeout(Duration::from_secs(8),
        handshake.connect::<DebugProxyClient<Box<dyn ReadWrite>>>(adapter)).await {
        Ok(Ok(v)) => v, _ => return "developer_services_unavailable",
    };
    let mut debug = DebugProxyClient::new(ReadBudget { inner: debug.into_inner(), left: 65536 });
    attach_detach(&mut debug, r.host_pid, r.expires_at).await
}

/// Disabled transport boundary. No input is read and no tunnel is opened.
/// Host cancellation cannot yet prove debugger cleanup after extension death.
/// The dormant protocol implementation above is NOT an enabled JIT feature.
/// # Safety
/// No pointer is dereferenced in this disabled revision.
#[no_mangle]
pub unsafe extern "C" fn al_jit68_helper_run(_input: *const u8, _len: usize,
    _helper_identifier: *const c_char, _os_major: u32) -> *mut c_char {
    crate::ffi_util::cstr(r#"{"status":"helper_transport_unavailable"}"#)
}
#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt, DuplexStream};
    fn request() -> Request { Request {
        nonce:"01234567-89AB-CDEF-0123-456789ABCDEF".into(), host_pid:42,
        host_bundle_id:"com.example.mirsa".into(),
        host_executable:"/private/var/containers/Bundle/Application/A/Mirsa.app/Mirsa".into(),
        issued_at:100.0, expires_at:160.0, pairing:"YWJj".into(), target_host:"10.7.0.1".into(),
    }}
    #[test] fn disabled_ffi_never_reads_input_or_opens_transport() {
        let pointer = unsafe { al_jit68_helper_run(std::ptr::null(), usize::MAX,
            std::ptr::null(), 18) };
        assert!(!pointer.is_null());
        let result = unsafe { std::ffi::CStr::from_ptr(pointer) }.to_str().unwrap();
        assert_eq!(result, r#"{"status":"helper_transport_unavailable"}"#);
        unsafe { crate::al_string_free(pointer); }
    }
    #[test] fn rejects_self_stale_cross_app_and_invalid_addresses() {
        let r=request(); assert!(valid(&r,"com.example.mirsa.jithelper",43,101.0));
        assert!(!valid(&r,"com.example.mirsa.jithelper",42,101.0));
        assert!(!valid(&r,"com.other.mirsa.jithelper",43,101.0));
        assert!(!valid(&r,"com.example.mirsa.jithelper",43,161.0));
        let mut r=request();r.target_host="example.com".into();
        assert!(!valid(&r,"com.example.mirsa.jithelper",43,101.0));
    }
    #[test] fn swift_json_acronyms_roundtrip() {
        let raw = r#"{"nonce":"01234567-89AB-CDEF-0123-456789ABCDEF","hostPID":42,
          "hostBundleID":"com.example.mirsa","hostExecutable":"/var/A/Mirsa.app/Mirsa",
          "issuedAt":100,"expiresAt":160,"pairing":"AQID","targetHost":"10.7.0.1"}"#;
        let request: Request = serde_json::from_str(raw).unwrap();
        assert_eq!(request.host_pid,42);
        let receipt = serde_json::to_value(Receipt {nonce:request.nonce,
            host_pid:42, helper_pid:43, status:"detached"}).unwrap();
        assert_eq!(receipt["hostPID"],42);
        assert_eq!(receipt["helperPID"],43);
        assert!(receipt.get("pairing").is_none());
    }
    #[tokio::test] async fn unbounded_response_is_rejected() {
        let (local,mut remote)=tokio::io::duplex(64);
        remote.write_all(b"abcdefgh").await.unwrap();
        let mut bounded=ReadBudget{inner:local,left:4};
        let mut output=Vec::new();
        assert!(bounded.read_to_end(&mut output).await.is_err());
        assert_eq!(&output,b"abcd");
    }
    #[test] fn canonical_paths_reject_traversal() {
        assert_eq!(path("file:///private/var/containers/A"),path("/var/containers/A"));
        assert_eq!(path("/var/../mobile/A"),None);
        assert_eq!(path("file:///var/%2e%2e/A"),None);
    }
    async fn expect(stream:&mut DuplexStream, expected:&str, response:&str) {
        let mut cmd=Vec::new();let mut one=[0];
        loop {stream.read_exact(&mut one).await.unwrap();cmd.push(one[0]);if one[0]==b'#'{break}}
        stream.read_exact(&mut [0;2]).await.unwrap();
        assert_eq!(&cmd[1..cmd.len()-1],expected.as_bytes());
        let sum=response.bytes().fold(0u8,|a,b|a.wrapping_add(b));
        let packet=format!("+{}{}#{sum:02x}", '$', response);
        stream.write_all(packet.as_bytes()).await.unwrap();
        stream.read_exact(&mut one).await.unwrap(); assert_eq!(one[0],b'+');
    }
    #[tokio::test] async fn wire_attach_stop_detach() {
        let (local,mut remote)=tokio::io::duplex(4096);
        let server=tokio::spawn(async move {
            expect(&mut remote,"QSetDetachOnError:1","OK").await;
            expect(&mut remote,"vAttach;2a","T05thread:1;").await;
            expect(&mut remote,"D","OK").await;
        });
        assert_eq!(attach_detach(&mut DebugProxyClient::new(local),42,now()+30.0).await,"detached");
        server.await.unwrap();
    }
    #[tokio::test] async fn refused_attach_still_detaches() {
        let (local,mut remote)=tokio::io::duplex(4096);
        let server=tokio::spawn(async move {
            expect(&mut remote,"QSetDetachOnError:1","OK").await;
            expect(&mut remote,"vAttach;2a","E01").await;
            expect(&mut remote,"D","OK").await;
        });
        assert_eq!(attach_detach(&mut DebugProxyClient::new(local),42,now()+30.0).await,"attach_unconfirmed");
        server.await.unwrap();
    }
    #[tokio::test] async fn refuses_attach_without_disconnect_safety() {
        let (local,mut remote)=tokio::io::duplex(4096);
        let server=tokio::spawn(async move {expect(&mut remote,"QSetDetachOnError:1","").await;});
        assert_eq!(attach_detach(&mut DebugProxyClient::new(local),42,now()+30.0).await,"safe_detach_unavailable");
        server.await.unwrap();
    }
}
