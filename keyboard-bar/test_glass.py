#!/usr/bin/env python3
"""Glass presentation and byte-exact .38 behavior scope, not runtime visual proof."""
import hashlib, pathlib, subprocess, unittest
ROOT=pathlib.Path(__file__).resolve().parents[1]
BASE="fe3d3ab18bc845f548a8a7e1c7b940e772ad31d0"
# Exact reviewed integration and release/handoff project additions.
# Keep the original keyboard baseline, never a moving revision repin.
REVIEWED43 = {
    "ios-app/Apps/KeyboardBarSettingsView.swift": [
        # Exact inherited .62 project-policy integration, no geometry changes.
        ("ForEach(library.apps) { app in", "ForEach(library.apps.filter { !$0.projectPolicy.isArchived }) { app in"),
        (".disabled(signing.running)", ".disabled(signing.running || !app.projectPolicy.allowsMutation)"),
        ("    private func setEnabled(_ value: Bool, app: PersonalLibraryApp) {\n        do {\n",
         "    private func setEnabled(_ value: Bool, app: PersonalLibraryApp) {\n        do {\n"
         "            let projectLease = try library.beginMutation(for: app.id)\n"
         "            defer { library.mutationFence.end(projectLease) }\n"),
        (
            "            defer { library.mutationFence.end(projectLease) }\n",
            "            defer { library.mutationFence.end(projectLease) }\n"
            "            let ownership = PortableBackup43Ownership.shared\n"
            "            let mutation = try ownership.beginMutation()\n"
            "            defer { ownership.endMutation(mutation) }\n",
        ),
    ],
    "project.yml": [
        ('    from: 0.9.20\n', '    exactVersion: 0.9.21\n'),
        (
            '    SWIFT_VERSION: "5.0"\n'
            '    MARKETING_VERSION: "2.9.7"\n'
            '    CURRENT_PROJECT_VERSION: "8.539.1"\n',
            '    SWIFT_VERSION: "5.0"\n'
            '    SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) MIRSA_TOKEN_HANDOFF_FFI"\n'
            '    MIRSA_UPDATE_MANIFEST_URL: "https://approvingly-guilelessly-liberated-satyr.kitten.space/mirsa-update.json"\n'
            '    MARKETING_VERSION: "2.9.16"\n'
            '    CURRENT_PROJECT_VERSION: "8.544.69"\n',
        ),
        (
            '    DEVELOPMENT_TEAM: ""\n\npackages:\n',
            '    DEVELOPMENT_TEAM: ""\n'
            '  configs:\n'
            '    Debug:\n'
            '      SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) DEBUG MIRSA_TOKEN_HANDOFF_FFI MIRSA_SESSION_PROCESS_TESTS"\n'
            '\npackages:\n',
        ),
        (
            '      - path: ios-app\n        excludes:\n',
            '      - path: ios-app\n        excludes:\n'
            '          # Rejected bundle-secret receiver. Native-first layout2 is integrated separately.\n'
            '          - Apps/MirsaInstallHandoff.swift\n',
        ),
        (
            '          - "[Ff]ixtures/foreground/**"\n',
            "          # Standalone @main harness, executed by test-portablebackup43-ownership.py.\n"
            "          # Its draft-writer stub must not shadow Mirsa in hosted XCTest.\n"
            "          - PortableBackup43OwnershipTests.swift\n"
            # Exact standalone-target isolation reviewed in 2a27507. Native CI
            # retains every XCTest source; never repin the keyboard baseline.
            "          # Standalone executable fixtures retain their dedicated runners. They\n"
            "          # define @main/main or fixture-only host anchor ABI, never XCTest cases.\n"
            "          - MirsaGuestFileInventory55Tests.swift\n"
            "          - MirsaIGQuarantineCoordinator55Tests.swift\n"
            "          - MirsaIGQuarantineDurableTests.swift\n"
            "          - MirsaIGQuarantineTests.swift\n"
            "          - MirsaStorageNativeMemory55.swift\n"
            "          - MirsaTrustedHelpersAnchor55.swift\n"
            "          - MirsaInstallOwnership56Tests.c\n"
            "          - MirsaLaunchGenerationRegression.c\n"
            "          - MirsaNotesReadProbeCoreTests.c\n"
            "          - MirsaTrustedHelpersAnchor55.c\n"
            '          - "[Ff]ixtures/foreground/**"\n',
        ),
        (
            "packages:\n  SigningMP3Codec:\n",
            "packages:\n  EncryptedZip43:\n"
            "    path: vendor/EncryptedZip43\n  SigningMP3Codec:\n",
        ),
        (
            "    dependencies:\n      - package: SigningMP3Codec\n",
            "    dependencies:\n      - package: EncryptedZip43\n"
            "        product: EncryptedZip43C\n      - package: SigningMP3Codec\n",
        ),
    ],
}
def reviewed43_expected(path):
    expected = original(path)
    for before, after in REVIEWED43[path]:
        if expected.count(before) != 1:
            raise AssertionError("Reviewed integration anchor must be unique: " + path)
        expected = expected.replace(before, after, 1)
    return expected

def original(path):
    return subprocess.check_output(["git","show",BASE+":"+path],cwd=ROOT).decode()
class Glass(unittest.TestCase):
    def setUp(self):
        self.source=(ROOT/"keyboard-bar/KeyboardBar.m").read_text()
    def test_real_available_interactive_material(self):
        for token in ["UIBlurEffectStyleSystemMaterial","__IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_26_0","@available(iOS 26.0,*)","UIGlassEffectStyleRegular","nativeGlass.interactive=YES","_toolEffect.effect=effect;_emojiEffect.effect=effect;"]:
            self.assertIn(token,self.source)
        self.assertNotIn("nativeGlass.tintColor",self.source)
    def test_semantic_accessibility_and_highlight(self):
        self.assertIn('BOOL material=[@[@"automatic",@"adaptive",@"glass"] containsObject:KBPrefs()[@"colorMode"]];',self.source)
        self.assertIn("BOOL glass=material&&!UIAccessibilityIsReduceTransparencyEnabled();",self.source)
        self.assertIn("_toolCap.backgroundColor=glass?UIColor.clearColor:KBBarColor();",self.source)
        self.assertIn("return UIColor.secondarySystemBackgroundColor;",self.source)
        self.assertIn("configuration.baseBackgroundColor=UIColor.tertiarySystemFillColor;",self.source)
        self.assertNotIn("UIColor.systemBlueColor",self.source)
        self.assertNotIn("CAGradientLayer",self.source)
    def test_all_nonpresentation_source_exact_38(self):
        before=original("keyboard-bar/KeyboardBar.m")
        after=self.source
        # Only these four presentation spans may differ. All frame math, prefs,
        # emoji construction/order, responder ownership and actions remain exact.
        spans=[
            ('        return [UIColor colorWithDynamicProvider:', '    if([p[@"colorMode"] isEqual:@"custom"])'),
            ('        UIPasteControlConfiguration *configuration=', '        _paste=[[UIPasteControl alloc]'),
            ('    BOOL glass=[KBPrefs()', '    for(UIButton *button in _buttons.allValues)')
        ]
        alternatives=[
            '        return UIColor.secondarySystemBackgroundColor;',
            spans[1][0],
            '    BOOL material='
        ]
        for (start,end),replacementStart in zip(spans,alternatives):
            a=before.index(start);b=before.index(end,a)
            c=after.index(replacementStart);d=after.index(end,c)
            before=before[:a]+"PRESENTATION\n"+before[b:]
            after=after[:c]+"PRESENTATION\n"+after[d:]
        self.assertEqual(before,after)
    def test_frozen_geometry_emoji_tests_and_assets(self):
        paths=["keyboard-bar/RowGeometry.h","keyboard-bar/test_settings.py","keyboard-bar/test_geometry.py","keyboard-bar/test_source.py","ios-app/Apps/KeyboardBarConfiguration.swift","ios-app/Apps/KeyboardBarSettingsText.swift","live-edit","ios-app/LiveEditAssets","ios-app/InspectorAssets","ios-app/AddonAssets","ios-app/Sounds"]
        result=subprocess.run(["git","diff","--exit-code",BASE,"--",*paths,
            ":(exclude)ios-app/InspectorAssets/MirsaInspector.dylib",
            ":(exclude)ios-app/LiveEditAssets/MirsaLiveEdit.dylib",
            ":(exclude)live-edit/build-proof.json"],cwd=ROOT,capture_output=True,text=True)
        self.assertEqual(result.returncode,0,result.stdout)
        # Inherited v2 addon publication in b3771d9, not a moving baseline.
        for path in ["ios-app/InspectorAssets/MirsaInspector.dylib",
                     "ios-app/LiveEditAssets/MirsaLiveEdit.dylib", "live-edit/build-proof.json"]:
            with self.subTest(path=path):
                inherited=subprocess.check_output(["git","show","b3771d934ef17924f3b670f43d6f616be46fe834:"+path],cwd=ROOT)
                self.assertEqual(inherited, (ROOT/path).read_bytes())
    def test_exact_reviewed_fixture_lifecycle_and_diagnostics(self):
        # Only the reviewed fixture restoration and finite, failure-preserving
        # diagnostics differ. Production ownership/geometry and original checks
        # remain frozen separately, never repin the original baseline.
        self.assertEqual(hashlib.sha256((ROOT/"keyboard-bar/Tests.m").read_bytes()).hexdigest(),
                         "cf1094e4b30b77f61b822ffa654d647a33fe308893fc44771f4af217bfa5c54f")

    def test_exact_reviewed43_integration_only(self):
        # Whole-file equality permits only the anchored additions above. Moving,
        # duplicating, removing or altering the lease/package still fails.
        for path in REVIEWED43:
            with self.subTest(path=path):
                self.assertEqual(reviewed43_expected(path), (ROOT/path).read_text())

    def test_release68_version_delta_is_exact(self):
        expected = reviewed43_expected("project.yml")
        version = '    CURRENT_PROJECT_VERSION: "8.544.69"\n'
        self.assertEqual(expected.count(version), 1)
        self.assertEqual(expected, (ROOT/"project.yml").read_text())
        for replacement in ['', version + version,
                            version.replace("8.544.69", "8.544.65"),
                            version.replace("8.544.69", "8.544.67")]:
            with self.subTest(replacement=replacement):
                self.assertNotEqual(expected, expected.replace(version, replacement, 1))

        marketing = '    MARKETING_VERSION: "2.9.16"\n'
        self.assertEqual(expected.count(marketing), 1)
        for replacement in ["", marketing + marketing,
                            marketing.replace("2.9.16", "2.9.13"),
                            marketing.replace("2.9.16", "2.9.15")]:
            with self.subTest(marketing=replacement):
                self.assertNotEqual(expected, expected.replace(marketing, replacement, 1))

    def test_standalone_target_delta_rejects_partial_or_extra_exclusions(self):
        expected = reviewed43_expected("project.yml")
        before, after = next((before, after) for before, after in REVIEWED43["project.yml"]
                             if "# Standalone executable fixtures" in after)
        added = after.split("# Standalone executable fixtures", 1)[1].split('          - "[Ff]ixtures/foreground/**"', 1)[0]
        exclusions = [line for line in added.splitlines(keepends=True)
                      if line.startswith("          - ")]
        self.assertEqual(len(exclusions), 10)
        for line in exclusions:
            with self.subTest(exclusion=line.strip()):
                # No standalone main may leak back into the hosted target.
                self.assertNotEqual(expected, expected.replace(line, "", 1))
                # No existing XCTest or fixture source is altered by this audit.
                source = ROOT / "tests" / line.strip()[2:]
                self.assertTrue(source.is_file())
                self.assertNotIn("import XCTest", source.read_text())
        extra = "          - UnreviewedXCTest.swift\n"
        self.assertNotEqual(expected, expected.replace(after, after + extra, 1))

    def test_reviewed43_allowlist_is_narrow(self):
        for path, additions in REVIEWED43.items():
            expected = reviewed43_expected(path)
            for before, after in additions:
                with self.subTest(path=path, addition=after):
                    self.assertEqual(expected.count(after), 1)
                    self.assertNotEqual(expected, expected.replace(after, before, 1))
                    self.assertNotEqual(expected, expected.replace(after, after + after, 1))
            self.assertNotEqual(expected, expected + "// unrelated change\n")
if __name__=="__main__":
    unittest.main(verbosity=2)
