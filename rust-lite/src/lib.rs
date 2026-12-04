//! Minimal Mirsa Setup native core.
use std::ffi::{c_char,c_void};
mod connection;
mod minimal_tunnel;
mod connection_route;
mod connection_failure;
mod ffi_util;
mod pairing;
mod install_workspace;
mod ipa_editor;
mod policy;
mod sideload;
use pairing::{ALPairReadyCb,ALPairPinCb,ALPairResult};
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn al_pairing_run_host(
    bind_addr: *const c_char,
    port: u16,
    name: *const c_char,
    model: *const c_char,
    out_path: *const c_char,
    host_alt_irk_hex: *const c_char,
    ready_cb: ALPairReadyCb,
    pin_cb: ALPairPinCb,
    ctx: *mut c_void,
    out: *mut ALPairResult,
) -> i32 {
    pairing::run_host(
        bind_addr, port, name, model, out_path, host_alt_irk_hex,
        ready_cb, pin_cb, ctx, out,
    )
}

/// Free the heap strings inside an `ALPairResult`.
///
/// # Safety
/// `r` must be null or a `ALPairResult` populated by `al_pairing_run_host`.
#[no_mangle]
pub unsafe extern "C" fn al_pairing_result_free(r: *mut ALPairResult) {
    pairing::result_free(r)
}

#[no_mangle]
pub unsafe extern "C" fn al_string_free(p:*mut c_char){ffi_util::string_free(p)}
#[no_mangle]
pub unsafe extern "C" fn al_set_target_hosts(hosts: *const *const c_char, count: usize) -> i32 {
    let res = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let mut list = Vec::new();
        if !hosts.is_null() {
            for i in 0..count {
                let p = *hosts.add(i);
                if !p.is_null() {
                    let s = ffi_util::opt_str(p, "").trim().to_string();
                    if !s.is_empty() && !list.contains(&s) {
                        list.push(s);
                    }
                }
            }
        }
        connection::set_target_hosts(list);
        0
    }));
    res.unwrap_or(1)
}

/// Clear custom target host settings, reverting to default tunnel IP fallbacks.
#[no_mangle]
pub extern "C" fn al_clear_target_hosts() {
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        connection::clear_target_hosts();
    }));
}
