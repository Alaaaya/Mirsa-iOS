//! Request-scoped blocking prompt lifetime. Dropping an async caller cancels only its prompt.
use std::collections::HashSet;
use std::ffi::{c_char, c_void, CString};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
type Callback = extern "C" fn(*mut c_void, *const c_char) -> *mut c_char;
fn requests() -> &'static Mutex<HashSet<u64>> {
    static REQUESTS: OnceLock<Mutex<HashSet<u64>>> = OnceLock::new();
    REQUESTS.get_or_init(|| Mutex::new(HashSet::new()))
}
#[no_mangle]
pub extern "C" fn al_sl_prompt_is_active(id: u64) -> i32 {
    i32::from(requests().lock().map(|r| r.contains(&id)).unwrap_or(false))
}
pub struct Request {
    pub id: u64,
    callback: Callback,
    context: usize,
    complete: bool,
}
impl Request {
    pub fn new(callback: Callback, context: usize) -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(1);
        let id = NEXT.fetch_add(1, Ordering::Relaxed);
        requests().lock().unwrap().insert(id);
        Self { id, callback, context, complete: false }
    }
    pub fn complete(&mut self) { self.complete = true; }
}
impl Drop for Request {
    fn drop(&mut self) {
        requests().lock().unwrap().remove(&self.id);
        if self.complete { return; }
        // Cancellation messages MUST return immediately, never present UI or wait.
        // Remove from the registry first, so a delayed callback cannot register afterwards.
        let json = serde_json::json!({"kind":"cancel_prompt","request_id":self.id.to_string()});
        if let Ok(json) = CString::new(json.to_string()) {
            let response = (self.callback)(self.context as *mut c_void, json.as_ptr());
            if !response.is_null() {
                extern "C" { fn free(ptr: *mut c_void); }
                unsafe { free(response.cast()); }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    extern "C" fn cancellation(ctx: *mut c_void, json: *const c_char) -> *mut c_char {
        let calls = unsafe { &*(ctx as *const Mutex<Vec<u64>>) };
        let payload: serde_json::Value = serde_json::from_str(
            unsafe { std::ffi::CStr::from_ptr(json) }.to_str().unwrap()).unwrap();
        assert_eq!(payload["kind"], "cancel_prompt");
        let id = payload["request_id"].as_str().unwrap().parse::<u64>().unwrap();
        assert_eq!(al_sl_prompt_is_active(id), 0);
        calls.lock().unwrap().push(id);
        std::ptr::null_mut()
    }
    #[test]
    fn renewal_request_cancel_invalidates_before_delayed_callback_registration() {
        let calls = Mutex::new(Vec::<u64>::new());
        let request = Request::new(cancellation, &calls as *const _ as usize);
        let id = request.id;
        assert_eq!(al_sl_prompt_is_active(id), 1);
        drop(request);
        assert_eq!(al_sl_prompt_is_active(id), 0);
        assert_eq!(*calls.lock().unwrap(), vec![id]);
        let retry = Request::new(cancellation, &calls as *const _ as usize);
        assert_ne!(retry.id, id);
        assert_eq!(al_sl_prompt_is_active(retry.id), 1);
        drop(retry);
    }
    #[test]
    fn renewal_request_answer_retires_without_cancelling_another_prompt() {
        let calls = Mutex::new(Vec::<u64>::new());
        let mut request = Request::new(cancellation, &calls as *const _ as usize);
        let id = request.id;
        request.complete();
        drop(request);
        assert_eq!(al_sl_prompt_is_active(id), 0);
        assert!(calls.lock().unwrap().is_empty());
    }
}
