"""Private .69 source/IPA gates and workflow preservation, inert Linux fixtures only."""
import copy
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
import zipfile

import yaml

ROOT = Path(__file__).resolve().parents[2]
APP = "Payload/Mirsa.app/Info.plist"
EXT = "Payload/Mirsa.app/PlugIns/MirsaLiveActivity.appex/Info.plist"
PUBLIC68_SHA = "875ea3ab163187d5cb1071d0d04db22975c0768aab773d37c0d4fbd9e6d3bb8c"
PYTHON = [sys.executable] + (["-O"] if sys.flags.optimize else [])


def entries(build="8.544.75"):
    main = {"CFBundleIdentifier": "com.alaa.mirsa", "CFBundleShortVersionString": "3.8",
            "CFBundleVersion": build}
    return {APP: main, EXT: dict(main, CFBundleIdentifier="com.alaa.mirsa.liveactivity")}


class Private69IPATests(unittest.TestCase):
    def run_gate(self, content=None, accepted=False, private=True, extra_args=(), duplicate=None):
        content = entries() if content is None else content
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "fixture.ipa"
            with zipfile.ZipFile(path, "w") as archive:
                for name, value in content.items():
                    archive.writestr(name, plistlib.dumps(value) if isinstance(value, dict) else value)
                if duplicate is not None:
                    import warnings
                    with warnings.catch_warnings():
                        warnings.simplefilter("ignore", UserWarning)
                        archive.writestr(duplicate, plistlib.dumps(content[duplicate]))
            command = PYTHON + [str(ROOT / "scripts/verify-release298.py"), str(path)]
            if private:
                command.append("--private69")
            result = subprocess.run(command + list(extra_args), text=True, capture_output=True)
            self.assertEqual(result.returncode == 0, accepted, result.stdout + result.stderr)
            if accepted:
                proof = json.loads(result.stdout)
                self.assertEqual(proof["build"], "8.544.75" if private else "8.544.68")
                self.assertEqual(proof["version"], "3.8")
                self.assertEqual(proof["checkedMainAndExtensions"], 2)
                self.assertEqual(proof["sha256"], hashlib.sha256(path.read_bytes()).hexdigest())

    def test_exact_private69(self):
        self.run_gate(accepted=True)

    def test_unchanged_default68_accepts68(self):
        self.run_gate(entries("8.544.68"), accepted=True, private=False)

    def test_private69_rejected_without_flag(self):
        self.run_gate(private=False)

    def test_private_mode_rejects68(self):
        self.run_gate(entries("8.544.68"))

    def test_wrong_missing_or_mixed_versions_in_every_required_bundle(self):
        for name in (APP, EXT):
            for key, bad_values in (
                ("CFBundleVersion", ("8.544.68", "8.544.69", "8.544.70", "8.544.71", "8.544.72", "8.544.73", "8.544.74", 854475, None)),
                ("CFBundleShortVersionString", ("2.9.12", "2.9.17", "3.4", "3.6", "3.7", None)),
            ):
                for bad in bad_values:
                    with self.subTest(name=name, key=key, bad=bad):
                        content = entries()
                        if bad is None:
                            content[name].pop(key)
                        else:
                            content[name][key] = bad
                        self.run_gate(content)

    def test_exact_bundle_identities(self):
        for name in (APP, EXT):
            for bad in ("com.other.app", "com.alaa.mirsa.widget", "", None):
                with self.subTest(name=name, bad=bad):
                    content = entries()
                    if bad is None:
                        content[name].pop("CFBundleIdentifier")
                    else:
                        content[name]["CFBundleIdentifier"] = bad
                    self.run_gate(content)

    def test_missing_main_or_live_activity(self):
        for name in (APP, EXT):
            content = entries()
            content.pop(name)
            self.run_gate(content)

    def test_unexpected_extension_inventory_even_without_info(self):
        for name in (
            "Payload/Mirsa.app/PlugIns/Other.appex/Info.plist",
            "Payload/Mirsa.app/PlugIns/Other.appex/Other",
            "Other.appex/Info.plist",
            "Payload/Mirsa.app/PlugIns/MirsaLiveActivity.appex/Nested.appex/Info.plist",
        ):
            with self.subTest(name=name):
                content = entries()
                content[name] = dict(content[EXT])
                self.run_gate(content)

    def test_duplicate_archive_entries(self):
        for name in (APP, EXT):
            self.run_gate(duplicate=name)

    def test_wrong_main_path_and_qa_guards(self):
        cases = (
            lambda p: p.update({"Payload/Other.app/Info.plist": p.pop(APP)}),
            lambda p: p[APP].update(MirsaSetupMode=True),
            lambda p: p[APP].update(QASESSION46=True),
            lambda p: p.update({"Payload/session-reset46/Info.plist": {}}),
            lambda p: p.update({"Payload/../Other": b"x"}),
        )
        for case in cases:
            content = entries()
            case(content)
            self.run_gate(content)

    def test_no_arbitrary_version_override_or_unknown_flags(self):
        for args in (("--build", "8.544.75"), ("--private70",)):
            self.run_gate(extra_args=args)


class Private69SourceTests(unittest.TestCase):
    def fixture(self, folder, private=True):
        root = Path(folder)
        for name in (
            "scripts/test-release66-versions.py", "project.yml", "ios-app/Info.plist",
            "MirsaLiveActivity/Info.plist", ".github/workflows/final-bundle25.yml", "codemagic.yaml",
        ):
            out = root / name
            out.parent.mkdir(parents=True, exist_ok=True)
            data = (ROOT / name).read_bytes()
            if not private and name in ("project.yml", "ios-app/Info.plist", "MirsaLiveActivity/Info.plist"):
                data = data.replace(b"8.544.75", b"8.544.68")
            out.write_bytes(data)
        return root

    def run_gate(self, mutate=lambda r: None, accepted=False, private=True, extra_args=()):
        with tempfile.TemporaryDirectory() as folder:
            root = self.fixture(folder, private)
            mutate(root)
            command = PYTHON + [str(root / "scripts/test-release66-versions.py")]
            if private:
                command.append("--private69")
            result = subprocess.run(command + list(extra_args), text=True, capture_output=True)
            self.assertEqual(result.returncode == 0, accepted, result.stdout + result.stderr)

    def change_workflow(self, root, change):
        path = root / "codemagic.yaml"
        prefix, private = path.read_bytes().split(b"  mirsa-69-private:\n", 1)
        config = yaml.safe_load(b"mirsa-69-private:\n" + private)
        change(config["mirsa-69-private"])
        import textwrap
        path.write_bytes(prefix + textwrap.indent(yaml.safe_dump(config, sort_keys=False), "  ").encode())

    def test_private_source_exact(self):
        self.run_gate(accepted=True)

    def test_default_source68_still_accepts68(self):
        self.run_gate(accepted=True, private=False)

    def test_default_source69_rejected(self):
        self.run_gate(private=False, mutate=lambda r: (r / "project.yml").write_text(
            (r / "project.yml").read_text().replace("8.544.68", "8.544.75")))

    def test_private_source_rejects_any_wrong_source_version(self):
        for name in ("project.yml", "ios-app/Info.plist", "MirsaLiveActivity/Info.plist"):
            with self.subTest(name=name):
                self.run_gate(mutate=lambda r, n=name: (r / n).write_bytes(
                    (r / n).read_bytes().replace(b"8.544.75", b"8.544.68")))

    def test_public_workflow_must_remain68_in_both_modes(self):
        for private in (False, True):
            self.run_gate(private=private, mutate=lambda r: (r / ".github/workflows/final-bundle25.yml").write_bytes(
                (r / ".github/workflows/final-bundle25.yml").read_bytes().replace(b"8.544.68", b"8.544.75")))

    def test_original_private68_workflow_raw_bytes_immutable(self):
        self.run_gate(mutate=lambda r: (r / "codemagic.yaml").write_bytes(
            (r / "codemagic.yaml").read_bytes().replace(b"max_build_duration: 95", b"max_build_duration: 94", 1)))

    def test_private_workflow_exact_cap_machine_version_and_no_publication(self):
        changes = (
            lambda w: w.update(max_build_duration=47),
            lambda w: w.update(max_build_duration=45),
            lambda w: w.update(max_build_duration=True),
            lambda w: w.update(instance_type="mac_mini_m2_max"),
            lambda w: w["environment"]["vars"].update(MIRSA_RELEASE_BUILD="8.544.68"),
            lambda w: w.update(publishing={}),
            lambda w: w.update(triggering={}),
            lambda w: w["scripts"][0].update(script=w["scripts"][0]["script"] + "\nMIRSA_RELEASE_BUILD=8.544.68\n"),
        )
        for change in changes:
            self.run_gate(mutate=lambda r, c=change: self.change_workflow(r, c))

    def test_private_flag_not_an_arbitrary_version(self):
        self.run_gate(extra_args=("--build", "8.544.75"))


class Private69WorkflowTests(unittest.TestCase):
    def test_original_private68_bytes_and_all_original_gates(self):
        raw = (ROOT / "codemagic.yaml").read_bytes()
        prefix = raw.split(b"  mirsa-69-private:\n", 1)[0]
        self.assertEqual(hashlib.sha256(prefix).hexdigest(), PUBLIC68_SHA)
        workflows = yaml.safe_load(raw)["workflows"]
        old, new = workflows["mirsa-68-private"], workflows["mirsa-69-private"]
        self.assertEqual(new["max_build_duration"], 46)
        self.assertNotIn("triggering", new)
        self.assertNotIn("publishing", new)
        # Untouched mandatory sound, codec, inspector, and owned native rebuild steps.
        for i in (3, 4, 5, 6):
            self.assertEqual(new["scripts"][i]["script"], old["scripts"][i]["script"])
        for line in old["scripts"][1]["script"].splitlines():
            if line.strip():
                self.assertIn(line.replace("python3 scripts/test-release66-versions.py",
                                          "python3 scripts/test-release66-versions.py --private69"),
                              new["scripts"][1]["script"])
        expected_packaging = old["scripts"][8]["script"].replace(
            "python3 scripts/verify-release298.py build/Mirsa.ipa",
            "python3 scripts/verify-release298.py --private69 build/Mirsa.ipa\n"
            "python3 -O scripts/verify-release298.py --private69 build/Mirsa.ipa")
        self.assertEqual(new["scripts"][9]["script"], expected_packaging)
        self.assertIn("cargo test --locked --manifest-path vendor/MirsaLoopback/Cargo.toml",
                      new["scripts"][2]["script"])

    def test_full_ui_fixture_sdk_and_restore_order(self):
        workflow = yaml.safe_load((ROOT / "codemagic.yaml").read_bytes())["workflows"]["mirsa-69-private"]
        scripts = workflow["scripts"]
        self.assertIn("--target aarch64-apple-ios", scripts[7]["script"])
        sim = scripts[8]["script"]
        self.assertLess(sim.index("bash scripts/prepare-launch-fixtures25.sh"),
                        sim.index("python3 scripts/run-theme-uitests69.py"))
        self.assertIn('--sdk iphonesimulator --show-sdk-path', sim)
        self.assertIn("--target aarch64-apple-ios-sim", sim)
        self.assertIn('libraries[0].get("SupportedPlatformVariant") != "simulator"', sim)
        self.assertIn("trap on_exit EXIT", sim)
        self.assertIn("if actual != expected:", sim)
        self.assertIn("python3 scripts/run-theme-uitests69.py\nrestore_device\ntrap - EXIT INT TERM", sim)
        self.assertIn("bash build-ipa.sh", scripts[9]["script"])
        self.assertNotIn("bash build-ipa.sh", sim)
        for artifact in ("build/run-*/Tests.xcresult", "build/run-*/screens/**", "build/ffi69/*.json"):
            self.assertIn(artifact, workflow["artifacts"])

    def run_restore_fixture(self, action, expected_code, mutate_saved=False):
        workflow = yaml.safe_load((ROOT / "codemagic.yaml").read_bytes())["workflows"]["mirsa-69-private"]
        script = workflow["scripts"][8]["script"]
        # Execute only the exact restoration functions and swap, never cargo/xcode/UI.
        restore = script[script.index("restore_device() {"):script.index("# Full host app")]
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            framework = root / "AirliftFFI.xcframework"
            framework.mkdir()
            library = framework / "ios-arm64" / "libairlift_ffi.a"
            library.parent.mkdir()
            library.write_bytes(b"fresh-device-fixture-only")
            (framework / "Info.plist").write_bytes(plistlib.dumps({"AvailableLibraries": [{
                "SupportedPlatform": "ios", "SupportedArchitectures": ["arm64"],
                "LibraryIdentifier": "ios-arm64", "LibraryPath": "libairlift_ffi.a"}]}))
            expected = {p.relative_to(framework).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                        for p in framework.rglob("*") if p.is_file()}
            ffi = root / "build/ffi69"
            ffi.mkdir(parents=True)
            (ffi / "device-manifest.json").write_text(json.dumps(expected))
            simulator = ffi / "simulator.xcframework"
            simulator.mkdir()
            (simulator / "not-device").write_bytes(b"simulator-fixture-only")
            if mutate_saved:
                action = "printf tampered >> build/ffi69/device-selected.xcframework/ios-arm64/libairlift_ffi.a\n" + action
            shell = "set -euo pipefail\n" + restore + action
            result = subprocess.run(["bash"], input=shell, text=True, cwd=root, capture_output=True)
            self.assertEqual(result.returncode, expected_code, result.stdout + result.stderr)
            if not mutate_saved:
                actual = {p.relative_to(framework).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                          for p in framework.rglob("*") if p.is_file()}
                self.assertEqual(actual, expected)
                receipt = json.loads((ffi / "device-restored.json").read_text())
                self.assertIs(receipt["exactDeviceFrameworkRestored"], True)
                self.assertEqual(receipt["files"], expected)
                self.assertTrue((ffi / "simulator-used.xcframework/not-device").exists())
            else:
                self.assertFalse((ffi / "device-restored.json").exists())

    def test_exact_device_restored_after_ui_success(self):
        self.run_restore_fixture("true\nrestore_device\ntrap - EXIT INT TERM\n", 0)

    def test_exact_device_restored_but_ui_failure_remains_failure(self):
        self.run_restore_fixture("exit 23\n", 23)

    def test_exact_device_restored_on_termination(self):
        self.run_restore_fixture("kill -TERM $$\n", 143)

    def test_restore_digest_tampering_fails_closed(self):
        self.run_restore_fixture("exit 23\n", 1, mutate_saved=True)

    def test_all_embedded_scripts_parse_and_python_compiles(self):
        workflow = yaml.safe_load((ROOT / "codemagic.yaml").read_bytes())["workflows"]["mirsa-69-private"]
        import ast
        for step in workflow["scripts"]:
            script = step["script"]
            result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, step["name"] + result.stderr)
            lines = script.splitlines()
            for i, line in enumerate(lines):
                if "<<'PY" in line:
                    marker = line.split("<<'", 1)[1].split("'", 1)[0]
                    end = lines.index(marker, i + 1)
                    ast.parse("\n".join(lines[i + 1:end]), filename=step["name"] + "/" + marker)


if __name__ == "__main__":
    unittest.main()
