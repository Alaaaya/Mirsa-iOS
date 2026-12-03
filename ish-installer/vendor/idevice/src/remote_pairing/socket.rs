// Jackson Coxson

use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
use plist_macro::{plist, pretty_print_plist};
use serde::Serialize;
use serde_json::json;
use std::{fmt::Debug, pin::Pin};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tracing::{debug, trace, warn};

use crate::{
    IdeviceError, ReadWrite, RemoteXpcClient, remote_pairing::RPPAIRING_MAGIC, xpc::XPCObject,
};

pub trait RpPairingSocketProvider: Debug {
    fn send_plain(
        &mut self,
        value: impl Serialize,
        seq: usize,
    ) -> Pin<Box<dyn Future<Output = Result<(), IdeviceError>> + Send + '_>>;

    fn send_encrypted(
        &mut self,
        ciphertext: Vec<u8>,
        seq: usize,
    ) -> Pin<Box<dyn Future<Output = Result<(), IdeviceError>> + Send + '_>>;

    fn recv_plain<'a>(
        &'a mut self,
    ) -> Pin<Box<dyn Future<Output = Result<plist::Value, IdeviceError>> + Send + 'a>>;

    /// rppairing uses b64, while RemoteXPC uses raw bytes just fine
    fn serialize_bytes(b: &[u8]) -> plist::Value;
    fn deserialize_bytes(v: plist::Value) -> Option<Vec<u8>>;
}

#[derive(Debug)]
pub struct RpPairingSocket<R: ReadWrite> {
    pub inner: R,
    /// The value placed in the `originatedBy` field of every envelope we send.
    ///
    /// The host (the side that connects to a device and initiates pairing) sends
    /// `"host"`. The responder side - a "pairable host" that a device connects to
    /// and pairs *into* (see [`crate::remote_pairing::PairableHost`]) - sends
    /// `"device"`, because in rppairing terms it plays the accessory/responder role.
    originated_by: &'static str,
}

impl<R: ReadWrite> RpPairingSocket<R> {
    /// Creates a socket for the initiating host (sends `originatedBy: "host"`).
    pub fn new(socket: R) -> Self {
        Self {
            inner: socket,
            originated_by: "host",
        }
    }

    /// Creates a socket for the responder side (sends `originatedBy: "device"`).
    ///
    /// Use this when accepting a device-initiated pairing with
    /// [`crate::remote_pairing::PairableHost`].
    pub fn new_device(socket: R) -> Self {
        Self {
            inner: socket,
            originated_by: "device",
        }
    }


    async fn read_counted(&mut self, buf: &mut [u8], stage: &str) -> Result<(), IdeviceError> {
        let mut received = 0;
        while received < buf.len() {
            match self.inner.read(&mut buf[received..]).await {
                Ok(0) => {
                    super::observe_pairing(&format!("RX EOF stage={stage} bytes={received}/{}", buf.len()));
                    return Err(std::io::Error::from(std::io::ErrorKind::UnexpectedEof).into());
                }
                Ok(n) => {
                    received += n;
                    super::observe_pairing(&format!("RX read stage={stage} bytes={n} total={received}/{}", buf.len()));
                }
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(e) => {
                    super::observe_pairing(&format!("RX error stage={stage} kind={:?} bytes={received}/{}", e.kind(), buf.len()));
                    return Err(e.into());
                }
            }
        }
        Ok(())
    }
    async fn send_rppairing(&mut self, value: impl Serialize) -> Result<(), IdeviceError> {
        let value = serde_json::to_string(&value)?;
        let x = value.as_bytes();
        if x.is_empty() || x.len() > u16::MAX as usize { return Err(super::trust::reject()); }

        let mut frame = Vec::with_capacity(RPPAIRING_MAGIC.len() + 2 + x.len());
        frame.extend_from_slice(RPPAIRING_MAGIC);
        frame.extend_from_slice(&(x.len() as u16).to_be_bytes());
        frame.extend_from_slice(x);
        super::observe_pairing(&format!("TX frame bytes={}", frame.len()));
        self.inner.write_all(&frame).await.map_err(|e| {
            super::observe_pairing(&format!("TX error kind={:?}", e.kind()));
            e
        })?;
        self.inner.flush().await?;
        Ok(())
    }
}

impl<R: ReadWrite> RpPairingSocketProvider for RpPairingSocket<R> {
    fn send_plain(
        &mut self,
        value: impl Serialize,
        seq: usize,
    ) -> Pin<Box<dyn Future<Output = Result<(), IdeviceError>> + Send + '_>> {
        let v = json!({
            "message": {"plain": {"_0": value}},
            "originatedBy": self.originated_by,
            "sequenceNumber": seq
        });

        Box::pin(async move {
            self.send_rppairing(v).await?;
            Ok(())
        })
    }

    fn send_encrypted(
        &mut self,
        ciphertext: Vec<u8>,
        seq: usize,
    ) -> Pin<Box<dyn Future<Output = Result<(), IdeviceError>> + Send + '_>> {
        let v = json!({
            "message": {"streamEncrypted": {"_0": B64.encode(&ciphertext)}},
            "originatedBy": self.originated_by,
            "sequenceNumber": seq
        });

        Box::pin(async move {
            self.send_rppairing(v).await?;
            Ok(())
        })
    }

    fn recv_plain<'a>(
        &'a mut self,
    ) -> Pin<Box<dyn Future<Output = Result<plist::Value, IdeviceError>> + Send + 'a>> {
        Box::pin(async move {
            let mut magic = vec![0u8; RPPAIRING_MAGIC.len()];
            super::observe_pairing("RX awaiting frame magic");
            self.read_counted(&mut magic, "magic").await?;
            super::observe_pairing(if magic == RPPAIRING_MAGIC { "RX frame magic matches" } else { "RX frame magic MISMATCH" });

            if magic != RPPAIRING_MAGIC { return Err(super::trust::reject()); }
            let mut packet_len_bytes = [0u8; 2];
            self.read_counted(&mut packet_len_bytes, "length").await?;
            let packet_len = u16::from_be_bytes(packet_len_bytes);
            if packet_len == 0 { return Err(super::trust::reject()); }
            super::observe_pairing(&format!("RX declared frame bytes={packet_len}"));

            let mut value = vec![0u8; packet_len as usize];
            self.read_counted(&mut value, "payload").await?;

            debug!("recv_rppairing: {packet_len} json bytes");
            trace!(
                "recv_rppairing payload: {}",
                String::from_utf8_lossy(&value)
            );

            super::observe_pairing("RX complete payload; parsing JSON (payload not logged)");
            let value: serde_json::Value = serde_json::from_slice(&value)?;
            super::observe_pairing("RX JSON parsed");

            // Try plain first, then return the whole message dict for encrypted
            if let Some(v) = value
                .get("message")
                .and_then(|x| x.get("plain"))
                .and_then(|x| x.get("_0"))
            {
                Ok(plist::to_value(v).unwrap())
            } else {
                // Return the full message for encrypted handling
                Ok(plist::to_value(&value).unwrap())
            }
        })
    }

    fn serialize_bytes(b: &[u8]) -> plist::Value {
        plist!(B64.encode(b))
    }

    fn deserialize_bytes(v: plist::Value) -> Option<Vec<u8>> {
        if let plist::Value::String(v) = v {
            B64.decode(v).ok()
        } else {
            None
        }
    }
}

impl<R: ReadWrite> RpPairingSocketProvider for RemoteXpcClient<R> {
    fn send_plain(
        &mut self,
        value: impl Serialize,
        seq: usize,
    ) -> Pin<Box<dyn Future<Output = Result<(), IdeviceError>> + Send + '_>> {
        let value: plist::Value = plist::to_value(&value).expect("plist assert failed");
        let value: XPCObject = value.into();

        let v = crate::xpc!({
            "mangledTypeName": "RemotePairing.ControlChannelMessageEnvelope",
            "value": {
                "message": {"plain": {"_0": value}},
                "originatedBy": "host",
                "sequenceNumber": seq as u64
            }
        });
        debug!("Sending XPC: {v:#?}");

        Box::pin(async move {
            self.send_object(v, true).await?;
            Ok(())
        })
    }

    fn send_encrypted(
        &mut self,
        ciphertext: Vec<u8>,
        seq: usize,
    ) -> Pin<Box<dyn Future<Output = Result<(), IdeviceError>> + Send + '_>> {
        let v = crate::xpc!({
            "mangledTypeName": "RemotePairing.ControlChannelMessageEnvelope",
            "value": {
                "message": {"streamEncrypted": {"_0": ciphertext}},
                "originatedBy": "host",
                "sequenceNumber": seq as u64
            }
        });

        Box::pin(async move {
            self.send_object(v, true).await?;
            Ok(())
        })
    }

    fn recv_plain<'a>(
        &'a mut self,
    ) -> Pin<Box<dyn Future<Output = Result<plist::Value, IdeviceError>> + Send + 'a>> {
        Box::pin(async move {
            let msg = self.recv_root().await?;
            debug!("Received RemoteXPC {}", pretty_print_plist(&msg));
            let msg = msg.into_dictionary().and_then(|mut x| x.remove("value"));

            let msg = match msg {
                Some(v) => v,
                None => {
                    return Err(IdeviceError::UnexpectedResponse(
                        "missing value field in RemoteXPC message".into(),
                    ));
                }
            };

            // Try plain first
            if let Some(plain) = msg
                .as_dictionary()
                .and_then(|x| x.get("message"))
                .and_then(|x| x.as_dictionary())
                .and_then(|x| x.get("plain"))
                .and_then(|x| x.as_dictionary())
                .and_then(|x| x.get("_0"))
                .cloned()
            {
                return Ok(plain);
            }

            // Return the whole value dict for encrypted handling
            Ok(msg)
        })
    }

    fn serialize_bytes(b: &[u8]) -> plist::Value {
        plist::Value::Data(b.to_owned())
    }

    fn deserialize_bytes(v: plist::Value) -> Option<Vec<u8>> {
        if let plist::Value::Data(v) = v {
            Some(v)
        } else {
            warn!("Non-data passed to rppairingsocket::deserialize_bytes for RemoteXPC provider");
            None
        }
    }
}
