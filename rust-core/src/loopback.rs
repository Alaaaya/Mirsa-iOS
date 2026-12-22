use std::sync::Mutex;
use mirsa_loopback::Responder;
static SERVER: Mutex<Option<Responder>> = Mutex::new(None);

/// Keys point to exactly 32 readable bytes. Called only with on-device material.
#[no_mangle]
pub unsafe extern "C" fn al_loopback_start(server: *const u8, client_public: *const u8, port: u16) -> i32 {
    if server.is_null() || client_public.is_null() || port < 1024 { return 1; }
    let Ok(mut state) = SERVER.lock() else { return 2; };
    if state.is_some() { return 0; }
    let mut private = [0u8;32];
    let mut public = [0u8;32];
    private.copy_from_slice(std::slice::from_raw_parts(server,32));
    public.copy_from_slice(std::slice::from_raw_parts(client_public,32));
    let result = Responder::start(private, public, port);
    use zeroize::Zeroize;
    private.zeroize();
    match result {
        Ok(server) => { *state = Some(server); 0 }
        Err(_) => 3,
    }
}
#[no_mangle]
pub extern "C" fn al_loopback_stop() {
    if let Ok(mut state) = SERVER.lock() { *state = None; }
}
/// 0 stopped, 1 listening, 2 recent authenticated traffic.
#[no_mangle]
pub extern "C" fn al_loopback_status() -> i32 {
    match SERVER.lock() {
        Ok(state) => match state.as_ref() { None => 0, Some(s) if s.active() => 2, Some(_) => 1 },
        Err(_) => 0,
    }
}
