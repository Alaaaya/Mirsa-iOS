#!/usr/bin/env python3
"""Compile exact production selector/identity/profile planner offline, no device SDK."""
from pathlib import Path
import subprocess, tempfile, shutil, re
ROOT=Path(__file__).resolve().parents[1]
src=ROOT/'rust-core/src'
identity=(src/'install_identity.rs').read_text()
nested=(src/'personal_nested.rs').read_text()
def function(text, name):
    start=re.search(r"fn "+name+r"(?:<[^>]*>)?\(",text).start()
    opening=text.index('{',start); depth=1; end=opening+1
    while depth:
        if text[end]=='{': depth+=1
        elif text[end]=='}': depth-=1
        end+=1
    return text[start:end]
# Exact production definitions, not a parallel decision implementation.
core=identity[identity.index('const APP:'):identity.index('fn group_status(')]
core += '\n'+function(identity,'authorized')+'\n'+function(identity[identity.index("fn installed<'a>"):],'installed')
# Compile the actual filesystem inventory/reference rewriter used by fresh
# registration, alongside the existing pure profile authorization helpers.
helpers = nested[:nested.index('pub(super) fn select_profile(')]
helpers += '\n'+function(nested, 'rewrite_refs')+'\npub(super) '+function(nested, 'rewrite')
helpers += '\npub(super) '+function(nested, 'authorized')
helpers = 'mod nested {\n'+helpers+'\n}'
helpers += '\n#[derive(Default)] pub(crate) struct Options { pub remove_extensions:bool, pub remove_watch:bool, pub remove_app_clips:bool }\n'
helpers += function((src/'personal_sign.rs').read_text(), 'matches_id')
snapshot=(src/'install_signing_snapshot.rs').read_text()
snapshot_core=snapshot[snapshot.index('pub(crate) struct Snapshot'):snapshot.index('fn parse_intent(')]
snapshot_tests = [
    'fresh_normalization_rewrites_tree_refs_then_requires_new_lookup',
    'updates_and_self_keep_identity_without_touching_owned_files',
    'final_lookup_enforces_expected_setup_route',
    'setup_route_must_stay_stable_until_upload',
    'same_id_nested_relocation_stops_before_upload',
    'snapshot_restores_main_and_each_extension_from_its_actual_profile',
    'observed_registration_groups_and_team_are_strict',
    'no_inference_from_prefix_or_main_identity_for_unknown_extension',
    'fresh_snapshot_cannot_bypass_selected_profile_capabilities_or_groups',
    'intent_is_explicit_and_unknown_is_not_sign_only',
    'update_over_44_keeps_wildcard_keychain_and_groups_exactly',
    'genuine_mismatch_still_stops_with_readable_field_and_values',
    'unreadable_installed_keychain_value_is_named_not_opaque',
]
snapshot_module='mod snapshot { use super::{plan,installed,setup_route45,nested}; use plist::{Dictionary,Value}; use std::{collections::{BTreeMap,BTreeSet,HashMap},path::{Path,PathBuf}};\n'+snapshot_core+'\n'+function(snapshot,'identity')+'\n'+function(snapshot,'entry')+'\n'+function(snapshot,'parse_intent')+'\n'+function(snapshot,'installed44')+'\n'+function(snapshot,'free_profile')+'\n'+'\n'.join('#[test] '+function(snapshot,name) for name in snapshot_tests)+'\n}'

with tempfile.TemporaryDirectory(prefix='setup-runtime45-') as tmp:
    p=Path(tmp);(p/'src').mkdir()
    (p/'Cargo.toml').write_text('[package]\nname="setup-runtime45"\nversion="0.1.0"\nedition="2021"\n[dependencies]\nplist="=1.10.1"\n')
    shutil.copyfile(ROOT/'rust-core/Cargo.lock',p/'Cargo.lock')
    prefix='use plist::{Dictionary,Value}; use std::collections::{BTreeSet,HashMap};\n'
    walk_source=(src/'ipa_editor.rs').read_text()
    walk = 'mod ipa_editor { use std::{path::{Path,PathBuf},fs}; type Result<T> = std::result::Result<T,String>; fn err(e:impl std::fmt::Display)->String { e.to_string() }\n'
    # Keep the production worker-local cancellation scope and checkpoint intact.
    # walk_depth now depends on them even when Setup has no opt-in scope.
    walk += walk_source[walk_source.index('thread_local! {'):walk_source.index('fn target_copy<')]
    walk += re.search(r'const ENTRY_LIMIT[^;]+;',walk_source).group(0)+'\n'
    walk += 'pub(crate) '+function(walk_source,'walk')+'\n'+function(walk_source,'walk_depth')+'\n'
    walk += r'''
#[cfg(test)] mod cancellation_fixture_tests {
    use super::*;
    #[test]
    fn actual_walk_honors_marker_deadline_and_scope_reset() {
        let root = std::env::temp_dir().join(format!("setup-walk-{}-{}",
            std::process::id(), std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        fs::create_dir(&root).unwrap();
        let marker = root.join("cancel");
        fs::write(root.join("owned-fixture"), b"fixture").unwrap();
        assert!(walk(&root, &mut Vec::new()).is_ok());
        let scope = TargetCancellationScope::begin(marker.to_str().unwrap());
        assert!(walk(&root, &mut Vec::new()).is_ok());
        fs::write(&marker, []).unwrap();
        assert_eq!(walk(&root, &mut Vec::new()).unwrap_err(), "Target inspection cancelled");
        // Direct recursive entry must honor the same production checkpoint.
        assert_eq!(walk_depth(&root, &mut Vec::new(), 1).unwrap_err(), "Target inspection cancelled");
        fs::remove_file(&marker).unwrap();
        TARGET_CANCELLATION.with(|v| v.borrow_mut().as_mut().unwrap().1 = std::time::Instant::now());
        assert!(walk(&root, &mut Vec::new()).is_err());
        drop(scope);
        assert!(walk(&root, &mut Vec::new()).is_ok());
        fs::remove_dir_all(&root).unwrap();
    }
}
'''
    walk += '\n}\n'
    (p/'src/lib.rs').write_text(walk+'mod personal_sign { pub(crate) use crate::identity::Options; }\nmod identity {\n'+prefix+helpers+f'\n#[path="{src / "fresh_registration51.rs"}"] mod fresh_registration51;\n'+'\n'+core+'\n'+snapshot_module+f'\n#[path="{src / "install_identity_plan.rs"}"] mod plan;\n#[path="{src / "setup_install_route45.rs"}"] mod setup_route45;\n'+(ROOT/'tests/SetupRuntime45Tests.rs').read_text()+'\n}')
    subprocess.run(['cargo','test','--offline','--manifest-path',str(p/'Cargo.toml')],check=True,timeout=180)
