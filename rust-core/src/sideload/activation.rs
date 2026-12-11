//! Issuance and activation share a short synchronous lock. Never hold it across await.
use std::sync::{Mutex, OnceLock};

const STALE: &str = "Account operation superseded";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Lease(u64);

impl Lease {
    pub(super) fn raw(self) -> u64 { self.0 }
    pub(super) fn from_raw(value: u64) -> Result<Self, String> {
        if value == 0 { Err(STALE.into()) } else { Ok(Self(value)) }
    }
}

#[derive(Default)]
struct Authority(Mutex<u64>);

impl Authority {
    fn begin(&self) -> Result<Lease, String> {
        let mut epoch = self.0.lock().map_err(|_| STALE.to_string())?;
        *epoch = epoch.checked_add(1).ok_or(STALE)?;
        Ok(Lease(*epoch))
    }

    fn apply<T>(&self, lease: Lease, publish: impl FnOnce() -> T) -> Result<T, String> {
        let epoch = self.0.lock().map_err(|_| STALE.to_string())?;
        if *epoch != lease.0 { return Err(STALE.into()); }
        // The lock remains held THROUGH publication, not merely the equality check.
        Ok(publish())
    }
}
fn authority() -> &'static Authority {
    static AUTHORITY: OnceLock<Authority> = OnceLock::new();
    AUTHORITY.get_or_init(Authority::default)
}
pub(super) fn begin() -> Result<Lease, String> { authority().begin() }
pub(super) fn apply<T>(lease: Lease, publish: impl FnOnce() -> T) -> Result<T, String> {
    authority().apply(lease, publish)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Barrier};
    use std::thread;

    #[test]
    fn suspended_password_login_cannot_replace_new_token_session() {
        let authority = Arc::new(Authority::default());
        let active = Arc::new(Mutex::new("original"));
        let started = Arc::new(Barrier::new(2));
        let resume = Arc::new(Barrier::new(2));
        let a = authority.clone(); let state = active.clone();
        let s = started.clone(); let r = resume.clone();
        let old = thread::spawn(move || {
            let lease = a.begin().unwrap();
            s.wait(); r.wait(); // deterministic suspended network operation
            a.apply(lease, || *state.lock().unwrap() = "old-password")
        });
        started.wait();
        let token = authority.begin().unwrap();
        authority.apply(token, || *active.lock().unwrap() = "new-token").unwrap();
        resume.wait();
        assert!(old.join().unwrap().is_err());
        assert_eq!(*active.lock().unwrap(), "new-token");
    }

    #[test]
    fn manual_login_invalidates_suspended_token_candidate() {
        let a = Authority::default();
        let token = a.begin().unwrap();
        let manual = a.begin().unwrap();
        let mut active = "old";
        a.apply(manual, || active = "manual").unwrap();
        assert!(a.apply(token, || active = "token").is_err());
        assert_eq!(active, "manual");
    }

    #[test]
    fn logout_invalidates_both_inflight_kinds_and_stale_logout_cannot_clear_new_login() {
        let a = Authority::default();
        let password = a.begin().unwrap();
        let token = a.begin().unwrap();
        let logout = a.begin().unwrap();
        let mut active = Some("old");
        a.apply(logout, || active = None).unwrap();
        assert!(a.apply(password, || active = Some("password")).is_err());
        assert!(a.apply(token, || active = Some("token")).is_err());
        let newer = a.begin().unwrap();
        a.apply(newer, || active = Some("newer")).unwrap();
        assert!(a.apply(logout, || active = None).is_err());
        assert_eq!(active, Some("newer"));
    }

    #[test]
    fn issuance_cannot_cross_publication_check_and_write() {
        let a = Arc::new(Authority::default());
        let lease = a.begin().unwrap();
        let entered = Arc::new(Barrier::new(2));
        let release = Arc::new(Barrier::new(2));
        let a2 = a.clone(); let e = entered.clone(); let r = release.clone();
        let writer = thread::spawn(move || a2.apply(lease, || { e.wait(); r.wait(); }).unwrap());
        entered.wait();
        // Both old comparison and publication run in apply's same locked closure.
        assert!(a.0.try_lock().is_err());
        release.wait(); writer.join().unwrap();
        assert_ne!(a.begin().unwrap(), lease);
    }

    #[test]
    fn failed_request_does_not_publish_or_reinstate_old_lease() {
        let a = Authority::default();
        let old = a.begin().unwrap();
        let _failed = a.begin().unwrap();
        let mut active = "existing";
        assert!(a.apply(old, || active = "stale").is_err());
        assert_eq!(active, "existing");
    }
}
