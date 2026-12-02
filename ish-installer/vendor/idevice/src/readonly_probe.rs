//! Narrow opt-in safety policy for the Mirsa read-only diagnostic binary.
//! Other vendored consumers retain their normal behavior without this feature.
use crate::{IdeviceError, afc::opcode::AfcOpcode, afc::packet::AfcPacket};
fn denied() -> IdeviceError {
    IdeviceError::UnexpectedResponse("read-only probe policy refused request or size".into())
}
pub fn length(len: u64) -> Result<(), IdeviceError> {
    if len > 1024 * 1024 {
        Err(denied())
    } else {
        Ok(())
    }
}
pub fn afc_lengths(entire: u64, header: u64) -> Result<(), IdeviceError> {
    if header < 40 || entire < header {
        return Err(denied());
    }
    length(entire)
}
pub fn afc_request(p: &AfcPacket) -> Result<(), IdeviceError> {
    let allowed = match p.header.operation {
        AfcOpcode::GetDevInfo => p.header_payload.is_empty(),
        AfcOpcode::ReadDir => p.header_payload == b"/" || p.header_payload == b"/\0",
        _ => false,
    };
    if !allowed || !p.payload.is_empty() {
        return Err(denied());
    }
    afc_lengths(p.header.entire_len, p.header.header_payload_len)
}
pub fn plist_length(len: u64, discovery: bool) -> Result<(), IdeviceError> {
    let max = if discovery { 16 * 1024 * 1024 } else { 1024 * 1024 };
    if len > max { Err(denied()) } else { Ok(()) }
}
pub fn plist_request(value: &plist::Value) -> Result<(), IdeviceError> {
    plist_request_scoped(value, false)
}
pub fn plist_request_scoped(value: &plist::Value, discovery: bool) -> Result<(), IdeviceError> {
    let d = value.as_dictionary().ok_or_else(denied)?;
    if d.len() == 3
        && d.get("Request").and_then(|v| v.as_string()) == Some("RSDCheckin")
        && d.get("ProtocolVersion").and_then(|v| v.as_string()) == Some("2")
        && d.get("Label").and_then(|v| v.as_string()) == Some("")
    {
        return Ok(());
    }
    if d.len() != 2 || d.get("Command").and_then(|v| v.as_string()) != Some("Lookup") {
        return Err(denied());
    }
    let c = d
        .get("ClientOptions")
        .and_then(|v| v.as_dictionary())
        .ok_or_else(denied)?;
    if discovery && c.len() == 1 && c.get("ApplicationType").and_then(|v| v.as_string()) == Some("User") {
        return Ok(());
    }
    if c.len() != 2 || c.get("ApplicationType").and_then(|v| v.as_string()) != Some("Any") {
        return Err(denied());
    }
    let ids = c
        .get("BundleIDs")
        .and_then(|v| v.as_array())
        .ok_or_else(denied)?;
    if ids.len() == 1 && ids[0].as_string() == Some("com.alaa.mirsa") {
        Ok(())
    } else {
        Err(denied())
    }
}
