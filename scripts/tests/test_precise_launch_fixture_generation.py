import pathlib, subprocess, unittest, yaml
ROOT = pathlib.Path(__file__).resolve().parents[2]

class FixturePreparation(unittest.TestCase):
    def test_existing_authentic_generation_is_preserved(self):
        original = (ROOT / "scripts/appstore/package-tests.sh").read_text()
        block = original[original.index('if [ ! -f "$ROOT/tests/fixtures/'):original.index('mkdir -p "$WORK/Sources/')]
        block = block.replace('echo "Patch #80: iOS SDK unavailable, skipping fixture generation (backend tests do not need them)." >&2',
                              'echo "iOS SDK required to generate authentic launch fixtures." >&2\n    exit 1')
        helper = (ROOT / "scripts/prepare-launch-fixtures25.sh").read_text()
        self.assertTrue(helper.endswith(block))
        subprocess.run(["bash", "-n", str(ROOT / "scripts/prepare-launch-fixtures25.sh")], check=True)

    def test_generation_precedes_xcodegen_and_preserves_all_test_gates(self):
        workflow = yaml.safe_load((ROOT / ".github/workflows/precise-build.yml").read_text())
        steps = workflow["jobs"]["build"]["steps"]
        prepare = next(i for i, s in enumerate(steps) if s.get("run") == "bash scripts/prepare-launch-fixtures25.sh")
        generate = next(i for i, s in enumerate(steps) if s.get("run") == "brew install xcodegen && xcodegen generate")
        self.assertLess(prepare, generate)
        self.assertNotIn("if", steps[prepare])
        canonical = (ROOT / "project.yml").read_text()
        for fixture in ["ExactLaunch25Fixture.ipa", "GenericLaunch25Fixture.ipa"]:
            self.assertIn(fixture, canonical)
        self.assertEqual((ROOT / ".github/workflows/precise-build.yml").read_text().count("inputs.compile_only != true"), 2)

if __name__ == "__main__":
    unittest.main()
