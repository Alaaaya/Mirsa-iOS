#!/usr/bin/env python3
"""Glass presentation and byte-exact .38 behavior scope, not runtime visual proof."""
import hashlib, pathlib, subprocess, unittest
ROOT=pathlib.Path(__file__).resolve().parents[1]
BASE="fe3d3ab18bc845f548a8a7e1c7b940e772ad31d0"
# Exact reviewed integration additions, never a moving revision repin.
REVIEWED43 = {
    "ios-app/Apps/KeyboardBarSettingsView.swift": [
        (
            "    private func setEnabled(_ value: Bool, app: PersonalLibraryApp) {\n"
            "        do {\n",
            "    private func setEnabled(_ value: Bool, app: PersonalLibraryApp) {\n"
            "        do {\n"
            "            let ownership = PortableBackup43Ownership.shared\n"
            "            let mutation = try ownership.beginMutation()\n"
            "            defer { ownership.endMutation(mutation) }\n",
        ),
    ],
    "project.yml": [
        (
            '          - "[Ff]ixtures/foreground/**"\n',
            "          # Standalone @main harness, executed by test-portablebackup43-ownership.py.\n"
            "          # Its draft-writer stub must not shadow Mirsa in hosted XCTest.\n"
            "          - PortableBackup43OwnershipTests.swift\n"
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


# Exact additive screenshot-fixture repair, not a new frozen-file hash.
REVIEWED_SCREENSHOT_FIXTURE = [('    KBFixtureStage(mode?@"real-keyboard-double":@"real-keyboard-single");\n'
  '    KBPrefs()[@"layout"]=mode?@"double":@"single";[KBShared reload];\n',
  '    KBFixtureStage(mode?@"real-keyboard-double":@"real-keyboard-single");\n'
  '    // Earlier configuration-negative tests intentionally empty tools and emoji.\n'
  '    // Each screenshot must instead exercise the complete requested row layout.\n'
  '    KBPrefs()[@"enabled"]=@YES;KBPrefs()[@"mode"]=@"both";KBPrefs()[@"emojiEnabled"]=@YES;\n'
  '    KBPrefs()[@"chosen"]=@[@"😀",@"❤️"];KBPrefs()[@"recent"]=@[];\n'
  '    KBPrefs()[@"toolOrder"]=KBToolKeys();KBPrefs()[@"enabledTools"]=KBToolKeys();\n'
  '    KBPrefs()[@"layout"]=mode?@"double":@"single";[KBShared reload];\n'),
 ('    CGRect capScreen=[win convertRect:[cap.superview convertRect:cap.frame toView:nil] '
  'toCoordinateSpace:win.screen.coordinateSpace];\n'
  '    CGFloat target=CGRectGetMinY(K);\n',
  '    CGRect capScreen=[win convertRect:[cap.superview convertRect:cap.frame toView:nil] '
  'toCoordinateSpace:win.screen.coordinateSpace];\n'
  '    UIView *emoji=[KBShared valueForKey:@"emojiCap"];\n'
  '    UIStackView *tools=[KBShared valueForKey:@"tools"],*emojis=[KBShared '
  'valueForKey:@"emojiStack"];\n'
  '    CHECK([KBPrefs()[@"mode"] isEqual:@"both"]&&[KBPrefs()[@"emojiEnabled"] boolValue]);\n'
  '    CHECK(tools.arrangedSubviews.count>KBToolKeys().count-1);\n'
  '    CHECK(emoji.hidden==(mode==0));\n'
  '    CHECK(mode==0||emojis.arrangedSubviews.count==2);\n'
  '    CHECK(fabs(KBShared.bounds.size.height-KBRowsHeight(KBRowHeight,mode!=0))<0.6);\n'
  '    if(mode){CHECK(CGRectGetMaxY(emoji.frame)<=CGRectGetMinY(cap.frame));}\n'
  '    CGFloat target=CGRectGetMinY(K);\n')]
REVIEWED_SCREENSHOT_FIXTURE += [('#import "KeyboardBar.m"', '#import "KeyboardBar.m"\n#import "KeyboardFixtureReadiness.h"'), ('    __block BOOL shown=NO;\n    id token=[NSNotificationCenter.defaultCenter addObserverForName:UIKeyboardDidShowNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){(void)n;shown=YES;}];\n    [tv becomeFirstResponder];[KBController attach:tv];\n    __weak KBFixtureApp *weakSelf=self;\n    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:6];\n    [NSTimer scheduledTimerWithTimeInterval:.2 repeats:YES block:^(NSTimer *timer){\n        KBFixtureApp *me=weakSelf;if(!me){[timer invalidate];return;}\n        if(!shown&&[deadline timeIntervalSinceNow]>0)return;\n        [timer invalidate];[NSNotificationCenter.defaultCenter removeObserver:token];\n        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/2),dispatch_get_main_queue(),^{[me measureKeyboard:mode textView:tv shown:shown];});\n    }];', '    // DidShow may predate observer registration when a keyboard session is reused.\n    // Require the live UIKit-hosted accessory and editing session, not a notification alone.\n    __block BOOL didShow=NO;\n    __block BOOL retried=NO;\n    __block NSUInteger consecutiveReady=0;\n    NSMutableArray *readiness=[NSMutableArray array];\n    id token=[NSNotificationCenter.defaultCenter addObserverForName:UIKeyboardDidShowNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){(void)n;didShow=YES;}];\n    [tv becomeFirstResponder];[KBController attach:tv];\n    __weak KBFixtureApp *weakSelf=self;\n    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:6];\n    [NSTimer scheduledTimerWithTimeInterval:.2 repeats:YES block:^(NSTimer *timer){\n        KBFixtureApp *me=weakSelf;if(!me){[timer invalidate];[NSNotificationCenter.defaultCenter removeObserver:token];return;}\n        UIWindow *keyboardWindow=KBShared.window;\n        CGRect liveBar=keyboardWindow?[KBShared convertRect:KBShared.bounds toCoordinateSpace:keyboardWindow.screen.coordinateSpace]:CGRectNull;\n        CGRect screen=me.window.screen.bounds;\n        CGRect liveIntersection=CGRectIntersection(liveBar,screen);\n        CGRect keyboardIntersection=CGRectIntersection(KBKeyboardScreenFrame,screen);\n        KBFixtureReadiness state={\n            .applicationActive=UIApplication.sharedApplication.applicationState==UIApplicationStateActive,\n            .sceneActive=!me.window.windowScene||me.window.windowScene.activationState==UISceneActivationStateForegroundActive,\n            .notSuspended=!KBSuspended,\n            .firstResponder=tv.isFirstResponder,\n            .activeField=KBActiveField==tv,\n            .accessoryOwned=tv.inputAccessoryView==KBShared,\n            .keyboardWindow=keyboardWindow&&keyboardWindow!=me.window&&!keyboardWindow.hidden&&keyboardWindow.alpha>0,\n            .accessoryVisible=!KBShared.hidden&&KBShared.alpha>0&&!CGRectIsNull(liveIntersection)&&liveIntersection.size.width>0&&liveIntersection.size.height>0,\n            .keyboardVisible=!CGRectIsNull(keyboardIntersection)&&keyboardIntersection.size.width>0&&keyboardIntersection.size.height>100\n        };\n        BOOL ready=KBFixtureKeyboardReady(state);\n        consecutiveReady=ready?consecutiveReady+1:0;\n        [readiness addObject:@{@"didShow":@(didShow),@"ready":@(ready),@"retried":@(retried),@"applicationActive":@(state.applicationActive),@"sceneActive":@(state.sceneActive),@"notSuspended":@(state.notSuspended),@"firstResponder":@(state.firstResponder),@"activeField":@(state.activeField),@"accessoryOwned":@(state.accessoryOwned),@"keyboardWindow":@(state.keyboardWindow),@"accessoryVisible":@(state.accessoryVisible),@"keyboardVisible":@(state.keyboardVisible),@"windowClass":keyboardWindow?NSStringFromClass(keyboardWindow.class):@"nil"}];\n        [[NSJSONSerialization dataWithJSONObject:readiness options:0 error:nil] writeToURL:KBFixtureOutput(mode?@"readiness-double.json":@"readiness-single.json") atomically:YES];\n        if(consecutiveReady<2&&[deadline timeIntervalSinceNow]>0){\n            // Exactly one real responder retry within the original six-second bound.\n            // Never fake lifecycle or keyboard notifications to satisfy readiness.\n            if(!ready&&!retried&&[deadline timeIntervalSinceNow]<3){\n                retried=YES;[tv resignFirstResponder];\n                dispatch_async(dispatch_get_main_queue(),^{[tv becomeFirstResponder];[KBController attach:tv];});\n            }\n            return;\n        }\n        [timer invalidate];[NSNotificationCenter.defaultCenter removeObserver:token];\n        [me measureKeyboard:mode textView:tv shown:consecutiveReady>=2];\n    }];')]

def original_fixture_bytes(source):
    for before, after in REVIEWED_SCREENSHOT_FIXTURE:
        if source.count(after) != 1:
            raise AssertionError("Screenshot fixture anchor must be unique and exact")
        source = source.replace(after, before, 1)
    return source.encode("utf-8")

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
        result=subprocess.run(["git","diff","--exit-code",BASE,"--",*paths],cwd=ROOT,capture_output=True,text=True)
        self.assertEqual(result.returncode,0,result.stdout)
        # Exact authorized harness-only lifecycle/JSON/screenshot recovery. The
        # production glass/geometry/assets remain frozen against BASE above.
        self.assertEqual(hashlib.sha256(original_fixture_bytes((ROOT/"keyboard-bar/Tests.m").read_text())).hexdigest(),
                         'f60a06b8553be3bb46efc1c0791fbb8f5b4c0cda1b87daec35a738d11e7626e3')
    def test_screenshot_fixture_allowlist_rejects_mutations(self):
        source = (ROOT/"keyboard-bar/Tests.m").read_text()
        expected = 'f60a06b8553be3bb46efc1c0791fbb8f5b4c0cda1b87daec35a738d11e7626e3'
        self.assertEqual(hashlib.sha256(original_fixture_bytes(source)).hexdigest(), expected)
        for before, after in REVIEWED_SCREENSHOT_FIXTURE:
            for changed in (source.replace(after, before, 1),
                            source.replace(after, after + after, 1),
                            source.replace(after, after.replace("CHECK(", "REMOVED_CHECK("), 1)
                            if "CHECK(" in after else source.replace(after, after[0] + "!" + after[1:], 1)):
                with self.subTest(change=changed):
                    with self.assertRaises(AssertionError):
                        original_fixture_bytes(changed)
        self.assertNotEqual(hashlib.sha256(original_fixture_bytes(source + "// unrelated\n")).hexdigest(), expected)

    def test_exact_reviewed43_integration_only(self):
        # Whole-file equality permits only the anchored additions above. Moving,
        # duplicating, removing or altering the lease/package still fails.
        for path in REVIEWED43:
            with self.subTest(path=path):
                self.assertEqual(reviewed43_expected(path), (ROOT/path).read_text())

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
