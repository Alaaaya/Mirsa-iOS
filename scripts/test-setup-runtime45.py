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
helpers='mod nested { use plist::Value;\n'+function((src/'personal_sign.rs').read_text(),'matches_id')+'\n'+function(nested,'valid_id')+'\n'+function(nested,'authorized')+'\n}'
# Compile the production rebase/reference writer too, using the same Node fields.
helpers=helpers[:-1]+"\nuse std::{collections::{BTreeMap,BTreeSet},path::PathBuf,fs}; type Result<T> = std::result::Result<T,String>; fn error(e:impl std::fmt::Display)->String{e.to_string()} pub(super) struct Node { pub path:PathBuf,pub id:String,pub framework:bool,pub info:Value }\n"+'\n'.join(function(nested,n) for n in ['id_map','rewrite_refs','rewrite'])+'\n}'
helpers=helpers.replace('fn id_map(', 'pub(super) fn id_map(').replace('fn rewrite(', 'pub(super) fn rewrite(')
# Child module consumers need visibility on these actual helpers.
helpers=helpers.replace('fn valid_id(', 'pub(super) fn valid_id(').replace('fn authorized(', 'pub(super) fn authorized(')
snapshot=(src/'install_signing_snapshot.rs').read_text()
snapshot_core=snapshot[snapshot.index('pub(crate) struct Snapshot'):snapshot.index('fn parse_intent(')]
snapshot_tests = [
    'suffixed_lookup_identity_registers_exact_groups_before_profiles',
    'setup_main_only_uses_candidate_profile_without_fabricating_installed_child',
    'final_lookup_enforces_expected_setup_route',
    'setup_route_must_stay_stable_until_upload',
    'same_id_nested_relocation_stops_before_upload',
    'snapshot_restores_main_and_each_extension_from_its_actual_profile',
    'no_inference_from_prefix_or_main_identity_for_unknown_extension',
    'fresh_snapshot_cannot_bypass_selected_profile_capabilities_or_groups',
    'intent_is_explicit_and_unknown_is_not_sign_only',
]
snapshot_module='mod snapshot { use super::{plan,installed,setup_route45,nested}; use plist::{Dictionary,Value}; use std::{collections::{BTreeMap,BTreeSet,HashMap},path::PathBuf};\n'+snapshot_core+'\n'+function(snapshot,'identity')+'\n'+function(snapshot,'entry')+'\n'+function(snapshot,'parse_intent')+'\n'+'\n'.join('#[test] '+function(snapshot,name) for name in snapshot_tests)+'\n}'

with tempfile.TemporaryDirectory(prefix='setup-runtime45-') as tmp:
    p=Path(tmp);(p/'src').mkdir()
    (p/'Cargo.toml').write_text('[package]\nname="setup-runtime45"\nversion="0.1.0"\nedition="2021"\n[dependencies]\nplist="=1.10.1"\n')
    shutil.copyfile(ROOT/'rust-core/Cargo.lock',p/'Cargo.lock')
    prefix='use plist::{Dictionary,Value}; use std::collections::{BTreeSet,HashMap};\n'
    (p/'src/lib.rs').write_text('mod identity {\n'+prefix+helpers+'\n'+core+'\n'+snapshot_module+f'\n#[path="{src / "install_identity_plan.rs"}"] mod plan;\n#[path="{src / "setup_install_route45.rs"}"] mod setup_route45;\n'+(ROOT/'tests/SetupRuntime45Tests.rs').read_text()+'\n}')
    subprocess.run(['cargo','test','--offline','--manifest-path',str(p/'Cargo.toml')],check=True,timeout=180)
