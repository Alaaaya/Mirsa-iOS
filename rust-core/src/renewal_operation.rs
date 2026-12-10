//! Per-call renewal control. Handles never own credentials or outlive their registry entry.
#[path = "prompt_request.rs"]
pub mod prompt_request;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use tokio::sync::Notify;

pub const CANCELLED: &str = "[RENEW-CANCELLED] Renewal cancelled before installation submission.";
pub const UNKNOWN: &str = "[RENEW-UNCONFIRMED] Installation may have been submitted. Open Mirsa to verify before retrying.";
pub const FOREGROUND: &str =
    "[RENEW-FOREGROUND] Open Mirsa to complete authentication, certificate selection or pairing.";
#[derive(Default)]
struct State {
    cancelled: bool,
    submitted: bool,
    rejected: bool,
    foreground: bool,
}
pub struct Operation {
    noninteractive: bool,
    journal: Mutex<Option<std::path::PathBuf>>,
    state: Mutex<State>,
    wake: Notify,
}
impl Default for Operation {
    fn default() -> Self {
        Self {
            noninteractive: true,
            journal: Mutex::default(),
            state: Mutex::default(),
            wake: Notify::new(),
        }
    }
}
impl Operation {
    pub fn set_journal(&self, path: std::path::PathBuf) -> Result<(), String> {
        let mut slot = self
            .journal
            .lock()
            .map_err(|_| "Renewal journal lock poisoned")?;
        if slot.is_some() {
            return Err("Renewal journal already set".into());
        }
        if path.exists() {
            return Err(UNKNOWN.into());
        }
        journal::write(&path, &serde_json::json!({"stage": "prepared"}))?;
        *slot = Some(path);
        Ok(())
    }
    pub fn cancel(&self) {
        self.state.lock().unwrap().cancelled = true;
        self.wake.notify_one();
    }
    pub fn checkpoint(&self) -> Result<(), String> {
        let s = self.state.lock().unwrap();
        if s.cancelled {
            Err(if s.submitted && !s.rejected {
                UNKNOWN
            } else {
                CANCELLED
            }
            .into())
        } else if s.foreground {
            Err(FOREGROUND.into())
        } else {
            Ok(())
        }
    }
    pub fn submit(&self) -> Result<(), String> {
        let mut s = self.state.lock().unwrap();
        if s.cancelled {
            return Err(CANCELLED.into());
        }
        if s.foreground {
            return Err(FOREGROUND.into());
        }
        if s.submitted {
            return Err(UNKNOWN.into());
        }
        // Publish durable uncertainty before the proxy may receive Install.
        if let Some(path) = self.journal.lock().unwrap().as_ref() {
            let mut receipt = journal::read(path)?;
            receipt["stage"] = "submitted".into();
            journal::write(path, &receipt)?;
        }
        s.submitted = true;
        Ok(())
    }
    pub fn require_foreground(&self) {
        self.state.lock().unwrap().foreground = true;
    }
    fn failure(&self, reason: String) -> String {
        let s = self.state.lock().unwrap();
        // After submission even a transport error is not proof of failure.
        if s.submitted && !s.rejected {
            UNKNOWN.into()
        } else if s.cancelled {
            CANCELLED.into()
        } else if s.foreground {
            FOREGROUND.into()
        } else {
            reason
        }
    }
    /// Reapply control state after the outer FFI panic/thread boundary too.
    /// A worker error after submission must never authorize a blind retry.
    pub fn normalize_result<T>(&self, result: Result<T, String>) -> Result<T, String> {
        result.map_err(|reason| self.failure(reason))
    }
    async fn cancelled(&self) {
        if self.state.lock().unwrap().cancelled {
            return;
        }
        // notify_one retains a permit if cancellation raced the flag check.
        self.wake.notified().await;
    }
}
fn registry() -> &'static Mutex<HashMap<u64, Arc<Operation>>> {
    static ITEMS: OnceLock<Mutex<HashMap<u64, Arc<Operation>>>> = OnceLock::new();
    ITEMS.get_or_init(Default::default)
}
pub fn get(id: u64) -> Result<Arc<Operation>, String> {
    registry()
        .lock()
        .unwrap()
        .get(&id)
        .cloned()
        .ok_or("Invalid renewal operation".into())
}
#[no_mangle]
pub extern "C" fn al_sl_renewal_create() -> u64 {
    al_sl_renewal_create_with_policy(1)
}
#[no_mangle]
pub extern "C" fn al_sl_renewal_create_with_policy(noninteractive: i32) -> u64 {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    registry().lock().unwrap().insert(
        id,
        Arc::new(Operation {
            noninteractive: noninteractive != 0,
            ..Operation::default()
        }),
    );
    id
}
#[no_mangle]
pub extern "C" fn al_sl_renewal_cancel(id: u64) {
    if let Ok(op) = get(id) {
        op.cancel();
    }
}
#[no_mangle]
pub extern "C" fn al_sl_renewal_free(id: u64) {
    registry().lock().unwrap().remove(&id);
}
#[path = "renewal_journal.rs"]
pub mod journal;
pub fn is_controlled() -> bool {
    CURRENT.try_with(|_| true).unwrap_or(false)
}
pub fn workspace_parent() -> Option<std::path::PathBuf> {
    CURRENT
        .try_with(|op| {
            op.journal
                .lock()
                .ok()?
                .as_ref()?
                .parent()
                .map(|p| p.join("Workspaces"))
        })
        .ok()
        .flatten()
}
pub fn record_target(receipt: &serde_json::Value) -> Result<(), String> {
    CURRENT
        .try_with(|op| {
            let slot = op
                .journal
                .lock()
                .map_err(|_| "Renewal journal lock poisoned")?;
            let path = slot
                .as_ref()
                .ok_or("Controlled install requires a durable renewal journal")?;
            let mut value = receipt.clone();
            value["stage"] = "prepared".into();
            value["install_confirmed"] = false.into();
            journal::write(path, &value)
        })
        .unwrap_or(Ok(()))
}
pub fn record_rejected() -> Result<(), String> {
    CURRENT
        .try_with(|op| {
            let mut state = op
                .state
                .lock()
                .map_err(|_| "Renewal control lock poisoned")?;
            let slot = op
                .journal
                .lock()
                .map_err(|_| "Renewal journal lock poisoned")?;
            let path = slot
                .as_ref()
                .ok_or("Controlled install requires a durable renewal journal")?;
            let mut value = journal::read(path)?;
            value["stage"] = "rejected".into();
            journal::write(path, &value)?;
            state.rejected = true;
            Ok(())
        })
        .unwrap_or(Ok(()))
}
pub fn record_confirmed(receipt: &serde_json::Value) -> Result<(), String> {
    CURRENT
        .try_with(|op| {
            let slot = op
                .journal
                .lock()
                .map_err(|_| "Renewal journal lock poisoned")?;
            let path = slot
                .as_ref()
                .ok_or("Controlled install requires a durable renewal journal")?;
            let mut value = receipt.clone();
            value["stage"] = "confirmed".into();
            value["install_confirmed"] = true.into();
            journal::write(path, &value)
        })
        .unwrap_or(Ok(()))
}

tokio::task_local! { pub static CURRENT: Arc<Operation>; }
// Swift Keychain callbacks are synchronous, so they share this task-local scope.
#[no_mangle]
pub extern "C" fn al_sl_renewal_is_noninteractive() -> i32 {
    CURRENT
        .try_with(|op| i32::from(op.noninteractive))
        .unwrap_or(0)
}
#[no_mangle]
pub extern "C" fn al_sl_renewal_require_foreground() {
    let _ = CURRENT.try_with(|op| op.require_foreground());
}
// Only background calls deny UI; cached callbacks consult the current operation.
pub fn deny_prompt() -> bool {
    CURRENT
        .try_with(|op| {
            if op.noninteractive {
                op.require_foreground();
                true
            } else {
                false
            }
        })
        .unwrap_or(false)
}
pub fn checkpoint() -> Result<(), String> {
    CURRENT.try_with(|op| op.checkpoint()).unwrap_or(Ok(()))
}
pub fn before_submit() -> Result<(), String> {
    CURRENT.try_with(|op| op.submit()).unwrap_or(Ok(()))
}
pub async fn run<T>(
    op: Arc<Operation>,
    work: impl std::future::Future<Output = Result<T, String>>,
) -> Result<T, String> {
    op.checkpoint()?;
    CURRENT
        .scope(op.clone(), async {
            // Prefer a terminal device receipt if it is already ready, not cancellation.
            tokio::select! { biased;
                result = work => op.normalize_result(result),
                _ = op.cancelled() => Err(op.failure(CANCELLED.into())),
            }
        })
        .await
}
#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn prompt_policy_is_operation_scoped_and_foreground_still_cancellable() {
        let bg = Arc::new(Operation::default());
        assert_eq!(
            run(bg, async {
                assert!(deny_prompt());
                checkpoint()
            })
            .await
            .unwrap_err(),
            FOREGROUND
        );
        let fg = Arc::new(Operation {
            noninteractive: false,
            ..Operation::default()
        });
        let c = fg.clone();
        assert_eq!(
            run(fg, async {
                assert_eq!(al_sl_renewal_is_noninteractive(), 0);
                assert!(!deny_prompt());
                c.cancel();
                checkpoint()
            })
            .await
            .unwrap_err(),
            CANCELLED
        );
        assert!(!deny_prompt());
    }
    #[tokio::test]
    async fn durable_gate_distinguishes_prepared_submitted_rejected_and_confirmed() {
        static SERIAL: AtomicU64 = AtomicU64::new(0);
        let dir = std::env::temp_dir().join(format!(
            "renew-gate-{}-{}",
            std::process::id(),
            SERIAL.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("receipt.json");
        let op = Arc::new(Operation::default());
        op.set_journal(path.clone()).unwrap();
        assert_eq!(journal::read(&path).unwrap()["stage"], "prepared");
        assert!(Operation::default().set_journal(path.clone()).is_err());
        let c = op.clone();
        let result = run(op, async {
            record_target(&serde_json::json!({"bundle_id":"com.example", "expires":123}))?;
            c.submit()?;
            assert_eq!(journal::read(&path).unwrap()["stage"], "submitted");
            assert_eq!(journal::read(&path).unwrap()["install_confirmed"], false);
            record_rejected()?;
            Err::<(), String>("terminal OS rejection".into())
        })
        .await;
        assert_eq!(result.unwrap_err(), "terminal OS rejection");
        assert_eq!(journal::read(&path).unwrap()["stage"], "rejected");
        std::fs::remove_file(&path).unwrap();
        let op = Arc::new(Operation::default());
        op.set_journal(path.clone()).unwrap();
        run(op, async {
            record_target(&serde_json::json!({"bundle_id":"com.example", "expires":124}))?;
            before_submit()?;
            record_confirmed(&serde_json::json!({"bundle_id":"com.example", "expires":124}))?;
            Ok(())
        })
        .await
        .unwrap();
        let receipt = journal::read(&path).unwrap();
        assert_eq!(receipt["stage"], "confirmed");
        assert_eq!(receipt["install_confirmed"], true);
        // Retained for catalog ACK, not cleared by native success or operation drop.
        assert_eq!(receipt["expires"], 124);
        std::fs::remove_dir_all(dir).unwrap();
    }
    #[tokio::test]
    async fn failed_durable_submission_gate_cannot_submit() {
        let dir = std::env::temp_dir().join(format!("renew-gate-fail-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("receipt.json");
        let op = Arc::new(Operation::default());
        op.set_journal(path.clone()).unwrap();
        std::fs::create_dir(path.with_extension("partial")).unwrap();
        assert!(op.submit().is_err());
        assert!(!op.state.lock().unwrap().submitted);
        assert_eq!(journal::read(&path).unwrap()["stage"], "prepared");
        std::fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn repeated_submission_on_owned_handle_is_rejected() {
        let op = Operation::default();
        op.submit().unwrap();
        assert_eq!(op.submit().unwrap_err(), UNKNOWN);
    }
    #[test]
    fn outer_worker_failure_after_submission_stays_unknown() {
        let op = Operation::default();
        op.submit().unwrap();
        let error = op
            .normalize_result::<()>(Err("worker panic".into()))
            .unwrap_err();
        assert_eq!(error, UNKNOWN);
    }
    #[test]
    fn outer_success_receipt_is_never_overwritten_by_late_cancellation() {
        let op = Operation::default();
        op.submit().unwrap();
        op.cancel();
        assert_eq!(
            op.normalize_result(Ok::<_, String>("terminal receipt"))
                .unwrap(),
            "terminal receipt"
        );
    }
    #[tokio::test]
    async fn cancel_before_work() {
        let op = Arc::new(Operation::default());
        op.cancel();
        assert_eq!(
            run(op, async {
                panic!("must not start");
                #[allow(unreachable_code)]
                Ok::<(), String>(())
            })
            .await
            .unwrap_err(),
            CANCELLED
        );
    }
    #[tokio::test]
    async fn pending_cancel_wakes() {
        let op = Arc::new(Operation::default());
        let other = op.clone();
        let work =
            tokio::spawn(
                async move { run(other, std::future::pending::<Result<(), String>>()).await },
            );
        tokio::task::yield_now().await;
        op.cancel();
        assert_eq!(work.await.unwrap().unwrap_err(), CANCELLED);
    }
    #[tokio::test]
    async fn submitted_failure_is_unknown() {
        let op = Arc::new(Operation::default());
        op.submit().unwrap();
        assert_eq!(
            run(op, async { Err::<(), _>("connection lost".into()) })
                .await
                .unwrap_err(),
            UNKNOWN
        );
    }
    #[tokio::test]
    async fn terminal_confirmation_wins() {
        let op = Arc::new(Operation::default());
        let c = op.clone();
        assert!(run(op, async {
            c.submit()?;
            c.cancel();
            Ok(())
        })
        .await
        .is_ok());
    }
    #[tokio::test]
    async fn no_ui_and_scoped() {
        assert!(!deny_prompt());
        let op = Arc::new(Operation::default());
        let e = run(op, async {
            assert!(deny_prompt());
            Err::<(), _>("aborted".into())
        })
        .await
        .unwrap_err();
        assert_eq!(e, FOREGROUND);
        assert!(!deny_prompt());
    }
    #[test]
    fn cancel_blocks_submission_and_handles_are_owned() {
        let id = al_sl_renewal_create();
        let op = get(id).unwrap();
        al_sl_renewal_cancel(id);
        al_sl_renewal_free(id);
        assert!(get(id).is_err());
        assert_eq!(op.submit().unwrap_err(), CANCELLED);
    }
    #[tokio::test]
    async fn cancellation_after_submit_without_receipt_is_unknown() {
        let op = Arc::new(Operation::default());
        let c = op.clone();
        let (submitted, ready) = tokio::sync::oneshot::channel();
        let work = tokio::spawn(async move {
            run(c, async {
                before_submit()?;
                submitted.send(()).unwrap();
                std::future::pending::<Result<(), String>>().await
            })
            .await
        });
        ready.await.unwrap();
        op.cancel();
        assert_eq!(work.await.unwrap().unwrap_err(), UNKNOWN);
    }
    #[tokio::test]
    async fn scope_does_not_leak_to_unrelated_work() {
        let op = Arc::new(Operation::default());
        run(op, async {
            assert!(deny_prompt());
            assert!(!tokio::spawn(async { deny_prompt() }).await.unwrap());
            Ok(())
        })
        .await
        .unwrap();
        assert!(!deny_prompt());
    }
    #[tokio::test]
    async fn cancellation_is_rechecked_at_submission_gate() {
        let op = Arc::new(Operation::default());
        let c = op.clone();
        let error = run(op, async {
            c.cancel();
            before_submit()
        })
        .await
        .unwrap_err();
        assert_eq!(error, CANCELLED);
    }
    #[test]
    fn registry_does_not_reuse_live_handles() {
        let a = al_sl_renewal_create();
        let b = al_sl_renewal_create();
        al_sl_renewal_cancel(a);
        assert!(get(a).unwrap().checkpoint().is_err());
        assert!(get(b).unwrap().checkpoint().is_ok());
        al_sl_renewal_free(a);
        al_sl_renewal_free(b);
    }
    #[tokio::test]
    async fn keychain_failure_stops_before_submission_without_leaking_policy() {
        assert_eq!(al_sl_renewal_is_noninteractive(), 0);
        let op = Arc::new(Operation::default());
        let e = run(op, async {
            assert_eq!(al_sl_renewal_is_noninteractive(), 1);
            al_sl_renewal_require_foreground();
            checkpoint()?;
            before_submit()
        })
        .await
        .unwrap_err();
        assert_eq!(e, FOREGROUND);
        assert_eq!(al_sl_renewal_is_noninteractive(), 0);
    }
}
