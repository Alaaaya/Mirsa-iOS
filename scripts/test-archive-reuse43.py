#!/usr/bin/env python3
"""Compile production editor/FFI in a small Cargo harness, no iOS signer build.

Only unrelated personal-sign/network endpoints are stubs. Archive, ZIP CRC,
extraction, production pack, JSON dispatch and worker threads are real sources.
CARGO_HOME/CARGO_TARGET_DIR may point to an existing healthy-host cache.
"""
import os
import json
from pathlib import Path
import subprocess
import shutil
import tempfile

repo = Path(__file__).resolve().parents[1]
rust = repo / "rust-core/src"
with tempfile.TemporaryDirectory(prefix="archive-reuse43-") as temp:
    target = Path(temp) / "rust-core"
    (target / "src").mkdir(parents=True)
    for item in ("loader", "hook-engine"):
        shutil.copytree(repo / item, target.parent / item)
    shutil.copytree(repo / "rust-core/tests/fixtures", target / "tests/fixtures")
    (target / "Cargo.toml").write_text('''[package]
name="archive-reuse43-contract"
version="0.1.0"
edition="2021"
[dependencies]
serde={version="1",features=["derive"]}
serde_json="1"
zip={version="=2.4.2",default-features=false,features=["deflate"]}
plist={version="=1.10.1",features=["enable_unstable_features_that_may_break_with_minor_version_bumps"]}
sha2="0.10"
hex="0.4"
tempfile="3"
memmap2="=0.9.12"
tar="0.4"
flate2="1"
lzma-rust2={version="0.22",default-features=false,features=["std","xz"]}
libc="0.2"
caseless="0.2"
unicode-normalization="0.1"
base64="0.22"
''')
    with (target / "Cargo.toml").open("a") as manifest:
        manifest.write("apple-codesign-quick={path=" + json.dumps(str(repo / "rust-core/vendor/apple-codesign-quick")) + "}\n")
    # Include the complete production editor through the FFI entry points.
    # Existing unrelated editor tests are excluded; dependency module tests
    # and archive_reuse's production pack/FFI tests remain included.
    editor = (rust / "ipa_editor.rs").read_text().split("#[cfg(test)]\nmod tests {",1)[0]
    # Retain the real production encryption regression module too, without
    # pulling unrelated signer/integration fixtures into this portable harness.
    full_editor = (rust / "ipa_editor.rs").read_text()
    encryption_tests = full_editor.split("#[cfg(test)]\nmod signing_encryption_tests {", 1)[1].split("\n#[cfg(test)]\nmod large_binary_tests {", 1)[0]
    editor += "\n#[cfg(test)]\nmod signing_encryption_tests {" + encryption_tests
    editor += "\n#[cfg(test)]\nmod target_cancellation63_tests {" + full_editor.split(
        "#[cfg(test)]\nmod target_cancellation63_tests {", 1)[1]
    for name in ("archive_reuse", "plugin_replacement", "tweak_import", "fat_macho", "existing_libraries", "load_control", "hook_engine", "injection_methods", "tweak_targets", "signing_progress", "runtime_libraries"):
        (target / "src" / (name + ".rs")).write_text((rust / (name + ".rs")).read_text())
    # Existing tweak_import module's external tests are part of compilation.
    for path in rust.glob("*_tests.rs"):
        (target / "src" / path.name).write_text(path.read_text())
    (target / "src/editor.rs").write_text(editor)
    (target / "src/lib.rs").write_text('''mod signing_progress;
mod personal_sign {
    #[derive(Default, serde::Deserialize)]
    pub struct Options {
        #[serde(default)] pub remove_extensions:bool,
        #[serde(default)] pub remove_watch:bool,
        #[serde(default)] pub remove_app_clips:bool,
    }
    #[derive(Default)] pub struct Verification {
        pub profile_verification:String, pub warnings:Vec<String>, pub device_authorization:String,
    }
    pub fn sign_with_options(_: &std::path::Path,_: &std::path::Path,_: &str,_: &str,_: &Options)->Result<Verification,String>{Err("Not part of archive harness".into())}
    pub fn actual_udid(_: &str)->Result<String,String>{Err("Not part of archive harness".into())}
    pub mod incoming_ipa {
        pub fn inspect_profile(_: &std::path::Path,_: &std::path::Path)->Result<(),String>{Err("Not part of archive harness".into())}
        pub fn inspect(_: &std::path::Path,_: &std::path::Path)->Result<(),String>{Err("Not part of archive harness".into())}
    }
}
mod editor;
''')
    subprocess.run(["cargo", "test", "--manifest-path", str(target / "Cargo.toml"), *os.sys.argv[1:]], check=True)
