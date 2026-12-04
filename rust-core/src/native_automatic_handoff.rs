//! V4 offline boundary policy. Not an operational channel or credential importer.
//! Concrete channel, identity, crypto and atomic-store adapters are intentionally
//! unavailable. No capability can be derived from an imported peer or bundle name.
//! This module has no filesystem, network, signing, legacy pairing or log calls.

use zeroize::Zeroizing;
#[path = "native_automatic_handoff/raw_pairing.rs"]
pub mod raw_pairing;
#[path = "native_automatic_handoff/crypto.rs"]
pub mod crypto;
#[path = "native_automatic_handoff/typed_credentials.rs"]
pub mod typed_credentials;
#[path = "native_automatic_handoff/house_arrest_gate.rs"]
pub mod house_arrest_gate;

const MAX_REQUEST: usize = 4096;
const MAX_ENVELOPE: usize = 524288;
const MAX_PAYLOAD: usize = 262144;
const MAX_HISTORY: usize = 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error { NotConfigured, Bound, Wire, Identity, Session, Channel, Expired,
    Generation, Replay, State, Payload, Persistence, Cancelled }
type Result<T> = std::result::Result<T, Error>;

/// Frames use u32 big endian lengths, bounded before allocation.
pub struct Frames<'a> { bytes: &'a [u8], at: usize }
impl<'a> Frames<'a> {
    pub fn new(bytes: &'a [u8], max: usize) -> Result<Self> {
        if bytes.len() > max { return Err(Error::Bound) }
        Ok(Self { bytes, at: 0 })
    }
    pub fn field(&mut self, max: usize) -> Result<&'a [u8]> {
        let end = self.at.checked_add(4).ok_or(Error::Bound)?;
        let prefix = self.bytes.get(self.at..end).ok_or(Error::Wire)?;
        let length = u32::from_be_bytes(prefix.try_into().map_err(|_| Error::Wire)?) as usize;
        if length > max { return Err(Error::Bound) }
        let stop = end.checked_add(length).ok_or(Error::Bound)?;
        let value = self.bytes.get(end..stop).ok_or(Error::Wire)?;
        self.at = stop;
        Ok(value)
    }
    pub fn exact(&mut self, expected: &[u8]) -> Result<()> {
        if self.field(expected.len())? != expected { return Err(Error::Wire) } Ok(())
    }
    pub fn fixed<const N: usize>(&mut self) -> Result<[u8;N]> {
        self.field(N)?.try_into().map_err(|_| Error::Wire)
    }
    pub fn integer(&mut self) -> Result<u64> { Ok(u64::from_be_bytes(self.fixed()?)) }
    pub fn finish(self) -> Result<()> {
        if self.at != self.bytes.len() { return Err(Error::Wire) } Ok(())
    }
}
fn device_id(bytes: &[u8]) -> Result<&str> {
    if bytes.is_empty() || bytes.len() > 128 ||
        !bytes.iter().all(|b| b.is_ascii_alphanumeric() || *b == b'-') {
        return Err(Error::Identity)
    }
    std::str::from_utf8(bytes).map_err(|_| Error::Identity)
}
#[derive(Clone, PartialEq, Eq)]
pub struct Request {
    pub id: [u8;32], pub generation: u64, pub challenge: [u8;32],
    pub recipient: [u8;32], pub created: u64, pub expires: u64,
    pub authority: [u8;32], pub target: [u8;32],
}
impl Request {
    pub fn parse(raw: &[u8]) -> Result<Self> {
        let mut f = Frames::new(raw, MAX_REQUEST)?;
        f.exact(b"MirsaNativeRefresh/v4/request")?;
        if f.integer()? != 4 { return Err(Error::Wire) }
        let r = Self { id:f.fixed()?, generation:f.integer()?, challenge:f.fixed()?,
            recipient:f.fixed()?, created:f.integer()?, expires:f.integer()?,
            authority:f.fixed()?, target:f.fixed()? };
        f.finish()?;
        if r.generation == 0 || r.id == [0;32] || r.challenge == [0;32] ||
            r.recipient == [0;32] || r.authority == [0;32] || r.target == [0;32] ||
            r.expires <= r.created || r.expires - r.created > 600 {
            return Err(Error::Wire)
        }
        // Primitive point validation and failed/zero exchange are crypto-adapter gates,
        // not inferred from this shape check.
        Ok(r)
    }
}
pub struct Aad<'a> {
    pub raw_request: &'a [u8], pub request: Request, pub sender: [u8;32],
    pub device: &'a str, pub target: [u8;32], pub authority: [u8;32],
}
impl<'a> Aad<'a> {
    pub fn parse(raw: &'a [u8]) -> Result<Self> {
        let mut f=Frames::new(raw, MAX_REQUEST+1024)?;
        f.exact(b"MirsaNativeRefresh/v4/aad")?;
        let raw_request=f.field(MAX_REQUEST)?;
        let request=Request::parse(raw_request)?;
        let sender=f.fixed()?;
        let device=device_id(f.field(128)?)?;
        let target=f.fixed()?;
        let authority=f.fixed()?;
        f.finish()?;
        if sender == [0;32] || target != request.target || authority != request.authority {
            return Err(Error::Identity)
        }
        Ok(Self {raw_request, request, sender, device, target, authority})
    }
}
pub struct Envelope<'a> {
    pub aad_raw: &'a [u8], pub aad: Aad<'a>, pub nonce:[u8;12],
    pub ciphertext: &'a [u8], pub tag:[u8;16],
}
impl<'a> Envelope<'a> {
    pub fn parse(raw:&'a [u8]) -> Result<Self> {
        let mut f=Frames::new(raw,MAX_ENVELOPE)?;
        f.exact(b"MirsaNativeRefresh/v4/envelope")?;
        let aad_raw=f.field(MAX_REQUEST+1024)?;
        let aad=Aad::parse(aad_raw)?;
        let nonce=f.fixed()?;
        let ciphertext=f.field(MAX_PAYLOAD)?;
        if ciphertext.is_empty() { return Err(Error::Wire) }
        let tag=f.fixed()?;
        f.finish()?;
        Ok(Self {aad_raw,aad,nonce,ciphertext,tag})
    }
}
/// Borrowed bytes only. No Debug/Display/serialization for secret-bearing structures.
pub struct Payload<'a> {
    pub pairing:&'a [u8], pub certificate:&'a [u8], pub key:&'a [u8], pub account:&'a str,
}
impl<'a> Payload<'a> {
    pub fn parse(raw:&'a [u8], aad:&Aad<'_>) -> Result<Self> {
        let mut f=Frames::new(raw, MAX_PAYLOAD)?;
        f.exact(b"MirsaNativeRefresh/v4/payload")?;
        if f.fixed::<32>()? != aad.request.id || f.integer()? != aad.request.generation ||
            f.fixed::<32>()? != aad.request.challenge ||
            device_id(f.field(128)?)? != aad.device ||
            f.fixed::<32>()? != aad.authority || f.fixed::<32>()? != aad.target {
            return Err(Error::Identity)
        }
        let pairing=f.field(65536)?;
        let certificate=f.field(16384)?;
        let key=f.field(16384)?;
        let account=std::str::from_utf8(f.field(320)?).map_err(|_|Error::Payload)?;
        if pairing.is_empty() || certificate.is_empty() || key.is_empty() ||
            account.is_empty() || account.chars().any(char::is_control) {
            return Err(Error::Payload)
        }
        f.finish()?;
        Ok(Self{pairing,certificate,key,account})
    }
}

/// Exact property-list validation is performed by the platform adapter before AFC.
/// No permissive string conversion; unknown keys/error dictionaries are rejected.
pub enum HouseReply<'a> { CompleteOnly, Error(&'a str), Malformed }
pub fn authorize_afc(reply:HouseReply<'_>)->Result<()> {
    match reply { HouseReply::CompleteOnly=>Ok(()), _=>Err(Error::Channel) }
}

#[derive(Clone, PartialEq, Eq)]
pub struct SessionBinding {
    /// Opaque instance identity from the trusted transport, NOT remote supplied.
    pub instance:[u8;32], pub live:String, pub saved:String,
    pub authority:[u8;32], pub signed_target:[u8;32],
}
impl SessionBinding {
    fn check(&self, request:&Request)->Result<()> {
        device_id(self.live.as_bytes())?;
        if self.instance == [0;32] || self.live != self.saved ||
            self.authority != request.authority || self.signed_target != request.target {
            return Err(Error::Identity)
        } Ok(())
    }
}
/// Must be implemented only by independently trusted adapters, not payload parsers.
pub trait PrivateChannel {
    fn binding(&mut self)->Result<SessionBinding>;
    fn vend_container_reply(&mut self)->Result<HouseReply<'static>>;
    fn private_fs_authority(&mut self)->Result<()>;
    fn read_bounded(&mut self,limit:usize)->Result<Vec<u8>>;
    fn recheck_unchanged(&mut self,request:&Request)->Result<()>;
}
#[derive(Clone, PartialEq, Eq)]
pub struct Pending {
    pub request:Request, pub raw:Vec<u8>, pub monotonic_deadline:u64,
    pub boot:[u8;32], pub verifying:bool,
}
#[derive(Clone, PartialEq, Eq)]
pub struct State {
    pub revision:u64, pub pending:Option<Pending>, pub consumed:Vec<[u8;32]>,
    /// Opaque handle owned by protected store; never a plaintext credential buffer.
    pub active:Option<[u8;32]>,
}
/// One serialized owner and one checked atomic state transaction. An implementation
/// claiming CAS via independent SecItem reads/writes or multiple processes is invalid.
pub trait AtomicStore {
    fn load(&mut self)->Result<State>;
    fn replace(&mut self,expected_revision:u64,new:State)->Result<()>;
}
/// Crypto and typed credential authority are mandatory separate adapters. No length
/// check can implement validate_credentials. The production factory is unavailable.
pub trait CredentialAuthority {
    fn decrypt(&mut self, pending:&Pending, envelope:&Envelope<'_>)->Result<Zeroizing<Vec<u8>>>;
    fn validate_credentials(&mut self,payload:&Payload<'_>,inspected:&typed_credentials::InspectedCredentials,aad:&Aad<'_>)->Result<[u8;32]>;
    fn verify_peer_once(&mut self,credential:[u8;32],request:&Request)->Result<()>;
}
pub trait Clock {
    fn utc(&mut self)->u64;
    fn monotonic(&mut self)->u64;
    fn boot(&mut self)->[u8;32];
}
fn check_pending(p:&Pending, clock:&mut impl Clock)->Result<()> {
    let now=clock.utc();
    if p.boot != clock.boot() || clock.monotonic() >= p.monotonic_deadline ||
        now >= p.request.expires || p.request.created > now.saturating_add(30) {
        return Err(Error::Expired)
    } Ok(())
}
fn recheck(store:&mut impl AtomicStore, expected:&State, clock:&mut impl Clock)->Result<()> {
    if store.load()? != *expected { return Err(Error::Generation) }
    check_pending(expected.pending.as_ref().ok_or(Error::State)?,clock)
}

fn same_session(channel:&mut impl PrivateChannel,expected:&SessionBinding,request:&Request,
    store:&mut impl AtomicStore,state:&State,clock:&mut impl Clock)->Result<()>{
    let current=channel.binding()?;
    recheck(store,state,clock)?;
    current.check(request)?;
    if current!=*expected{return Err(Error::Session)}Ok(())
}

/// Synchronous transaction engine. Platform actor must not yield around store calls.
/// Every transport/validation boundary is followed by state + clock revalidation.
/// Runtime factory intentionally absent; only offline adapters can instantiate this.
pub fn receive(store:&mut impl AtomicStore, channel:&mut impl PrivateChannel,
    authority:&mut impl CredentialAuthority, clock:&mut impl Clock)->Result<()> {
    let mut state=store.load()?;
    let pending=state.pending.clone().ok_or(Error::NotConfigured)?;
    if pending.verifying || state.consumed.contains(&pending.request.id) {
        return Err(Error::Replay)
    }
    if state.consumed.len() >= MAX_HISTORY { return Err(Error::Bound) }
    if Request::parse(&pending.raw)? != pending.request { return Err(Error::State) }
    check_pending(&pending,clock)?;
    let binding=channel.binding()?;
    recheck(store,&state,clock)?;
    binding.check(&pending.request)?;
    authorize_afc(channel.vend_container_reply()?)?;
    same_session(channel,&binding,&pending.request,store,&state,clock)?;
    channel.private_fs_authority()?;
    same_session(channel,&binding,&pending.request,store,&state,clock)?;
    // Unknown filesystem guarantees fail above, before any private content read.
    let bytes=channel.read_bounded(MAX_ENVELOPE)?;
    same_session(channel,&binding,&pending.request,store,&state,clock)?;
    let envelope=Envelope::parse(&bytes)?;
    if envelope.aad.raw_request != pending.raw || envelope.aad.request != pending.request ||
        envelope.aad.device != binding.live { return Err(Error::Identity) }
    let plain=authority.decrypt(&pending,&envelope)?;
    recheck(store,&state,clock)?;
    let payload=Payload::parse(&plain,&envelope.aad)?;
    let inspected=typed_credentials::inspect(&payload,envelope.aad.device,clock.utc())?;
    recheck(store,&state,clock)?;
    let candidate=authority.validate_credentials(&payload,&inspected,&envelope.aad)?;
    same_session(channel,&binding,&pending.request,store,&state,clock)?;
    // Reserve the one-shot peer operation before it can start. A crash here leaves
    // verifying=true, never a second peer RPC, and never replaces active credentials.
    let prior_revision=state.revision;
    state.revision=state.revision.checked_add(1).ok_or(Error::State)?;
    state.pending.as_mut().ok_or(Error::State)?.verifying=true;
    store.replace(prior_revision,state.clone())?;
    recheck(store,&state,clock)?;
    authority.verify_peer_once(candidate,&pending.request)?;
    recheck(store,&state,clock)?;
    let final_binding=channel.binding()?;
    recheck(store,&state,clock)?;
    final_binding.check(&pending.request)?;
    if binding != final_binding { return Err(Error::Session) }
    channel.recheck_unchanged(&pending.request)?;
    same_session(channel,&binding,&pending.request,store,&state,clock)?;
    let revision=state.revision;
    state.revision=state.revision.checked_add(1).ok_or(Error::State)?;
    state.pending=None;
    state.consumed.push(pending.request.id);
    state.active=Some(candidate);
    store.replace(revision,state)?;
    // No exposed candidate, signing, installation or cleanup-as-authority.
    Ok(())
}

#[cfg(test)]
#[path = "native_automatic_handoff/tests.rs"]
mod tests;
