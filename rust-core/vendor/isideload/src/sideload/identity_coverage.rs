//! Fail closed on anything the recursive signer could sign without this
//! operation's exact selected-profile plan. Keep traversal aligned with the
//! bundled signer's Frameworks/PlugIns/Watch/AppClips recursion.
use std::{collections::BTreeSet, path::Path};
use rootcause::prelude::*;

pub(super) fn validate(root: &Path, planned: &BTreeSet<String>) -> Result<(), Report> {
    let mut stack = vec![root.to_path_buf()];
    let mut observed = BTreeSet::new();
    let mut visited = 0;
    while let Some(bundle) = stack.pop() {
        visited += 1;
        if visited > 256 { return Err(report!("Identity coverage stopped: too many nested bundles.")); }
        let info = plist::Value::from_file(bundle.join("Info.plist"))?;
        let id = info.as_dictionary().and_then(|d| d.get("CFBundleIdentifier"))
            .and_then(plist::Value::as_string)
            .ok_or_else(|| report!("Identity coverage stopped: missing bundle identifier."))?;
        // Frameworks have no independently installed application identity.
        // Their nested app-like bundles still require an individual plan.
        if bundle == root || bundle.extension().and_then(|s| s.to_str()) != Some("framework") {
            if !planned.contains(id) || !observed.insert(id.to_owned()) {
                return Err(report!("Identity coverage stopped: a nested bundle has no unique selected-profile plan."));
            }
        }
        for folder in ["Frameworks", "PlugIns", "Watch", "AppClips"] {
            let dir = bundle.join(folder);
            if !dir.exists() { continue; }
            for (count, entry) in std::fs::read_dir(&dir)?.enumerate() {
                if count >= 1024 { return Err(report!("Identity coverage stopped: too many directory entries.")); }
                let entry = entry?;
                let path = entry.path();
                if entry.file_type()?.is_dir() && path.join("Info.plist").exists() { stack.push(path); }
            }
        }
    }
    if &observed != planned {
        return Err(report!("Identity coverage stopped: selected profile inventory differs from recursive signing inventory."));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{path::PathBuf, sync::atomic::{AtomicU64, Ordering}};
    static NEXT: AtomicU64 = AtomicU64::new(0);
    struct Fixture(PathBuf);
    impl Fixture {
        fn new() -> Self { Self(std::env::temp_dir().join(format!("identity-coverage-{}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed)))) }
        fn bundle(&self, path: &str, id: &str) {
            let path = self.0.join(path); std::fs::create_dir_all(&path).unwrap();
            let mut d = plist::Dictionary::new(); d.insert("CFBundleIdentifier".into(), id.into());
            plist::Value::Dictionary(d).to_file_xml(path.join("Info.plist")).unwrap();
        }
    }
    impl Drop for Fixture { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }
    fn ids(values: &[&str]) -> BTreeSet<String> { values.iter().map(|s| s.to_string()).collect() }
    #[test] fn root_and_top_level_extension_are_covered() {
        let f = Fixture::new(); f.bundle("A.app", "a"); f.bundle("A.app/PlugIns/B.appex", "b");
        assert!(validate(&f.0.join("A.app"), &ids(&["a", "b"])).is_ok());
    }
    #[test] fn watch_app_clip_and_deeper_extension_cannot_be_silently_signed() {
        for path in ["Watch/W.app", "AppClips/C.app", "PlugIns/E.appex/PlugIns/D.appex"] {
            let f = Fixture::new(); f.bundle("A.app", "a"); f.bundle(&format!("A.app/{path}"), "unplanned");
            if path.starts_with("PlugIns") { f.bundle("A.app/PlugIns/E.appex", "e"); }
            assert!(validate(&f.0.join("A.app"), &ids(&["a", "e"])).is_err());
        }
    }
    #[test] fn nested_app_inside_framework_requires_a_plan() {
        let f = Fixture::new(); f.bundle("A.app", "a"); f.bundle("A.app/Frameworks/F.framework", "f");
        assert!(validate(&f.0.join("A.app"), &ids(&["a"])).is_ok());
        f.bundle("A.app/Frameworks/F.framework/PlugIns/X.appex", "x");
        assert!(validate(&f.0.join("A.app"), &ids(&["a"])).is_err());
    }
    #[test] fn unknown_bundle_kind_duplicate_identity_and_extra_plan_all_stop() {
        let f = Fixture::new(); f.bundle("A.app", "a"); f.bundle("A.app/PlugIns/X.xpc", "x");
        assert!(validate(&f.0.join("A.app"), &ids(&["a"])).is_err());
        f.bundle("A.app/PlugIns/X.xpc", "a");
        assert!(validate(&f.0.join("A.app"), &ids(&["a"])).is_err());
        std::fs::remove_dir_all(f.0.join("A.app/PlugIns")).unwrap();
        assert!(validate(&f.0.join("A.app"), &ids(&["a", "missing"])).is_err());
    }
}
