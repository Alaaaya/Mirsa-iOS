//! Tunnel RPC available only after typed pinned authentication.
use super::{pinned_connection::PinnedRemoteSession,RpPairingSocketProvider};
use crate::IdeviceError;
use plist_macro::{plist,PlistExt};
use base64::Engine;
impl<R:RpPairingSocketProvider> PinnedRemoteSession<R> {
    pub async fn create_tcp_listener(&mut self)->Result<u16,IdeviceError> {
        let key=base64::engine::general_purpose::STANDARD.encode(self.tunnel_psk()?);
        let request=plist!({"request":{"_0":{"createListener":{"key":key,"transportProtocolType":"tcp"}}}});
        let response=self.request(request).await?;
        listener_port(&response)
    }
}
fn listener_port(response:&plist::Value)->Result<u16,IdeviceError> {
        let port=response.get_by("createListener").and_then(|c|c.get_by("port"))
            .and_then(|p|p.as_unsigned_integer()).and_then(|p|u16::try_from(p).ok())
            .filter(|p|*p!=0).ok_or_else(||IdeviceError::UnexpectedResponse("Invalid pinned tunnel listener".into()))?;
        Ok(port)
    }

#[cfg(test)] mod tests {
    use super::*;
    #[test] fn port_must_fit_u16_and_be_nonzero() {
        for value in [0_u64,65536,u64::MAX] {
            let response=plist!({"createListener":{"port":value}});
            assert!(listener_port(&response).is_err());
        }
        for value in [1_u64,65535] {
            let response=plist!({"createListener":{"port":value}});
            assert_eq!(listener_port(&response).unwrap(),value as u16);
        }
    }
    #[test] fn missing_and_wrong_type_response_rejected() {
        assert!(listener_port(&plist!({"createListener":{"port":"123"}})).is_err());
        assert!(listener_port(&plist!({"other":1})).is_err());
    }
}
