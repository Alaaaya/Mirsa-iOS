//! Minimal Mirsa Setup native core.
use std::ffi::c_char;
mod connection;
mod minimal_tunnel;
mod connection_route;
mod connection_failure;
mod ffi_util;
mod install_workspace;
mod ipa_editor;
mod policy;
mod sideload;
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

mod secure_transfer;
