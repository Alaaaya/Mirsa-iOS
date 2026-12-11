"""Executable host screenshot protocol regressions plus fixture source guards.

Source guards are not UIKit runtime proof; the exact-SHA CI remains mandatory.
"""
import ast
from collections import Counter
import subprocess
import json
import os
import plistlib
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = (ROOT / 'keyboard-bar/Tests.m').read_text()
SHELL = (ROOT / 'keyboard-bar/simulator-tests.sh').read_text()
MONITOR = SHELL.split("<<'PYRESULT'\n", 1)[1].split('\nPYRESULT', 1)[0]


class Followthrough(unittest.TestCase):
    def test_actual_keyboard_readiness_predicate_compiles_and_rejects_each_missing_signal(self):
        source = """
#include "KeyboardFixtureReadiness.h"
#include <assert.h>
int main(void) {
    KBFixtureReadiness ready={1,1,1,1,1,1,1,1,1};
    assert(KBFixtureKeyboardReady(ready));
    KBFixtureReadiness missing[]={
        {0,1,1,1,1,1,1,1,1},{1,0,1,1,1,1,1,1,1},
        {1,1,0,1,1,1,1,1,1},{1,1,1,0,1,1,1,1,1},
        {1,1,1,1,0,1,1,1,1},{1,1,1,1,1,0,1,1,1},
        {1,1,1,1,1,1,0,1,1},{1,1,1,1,1,1,1,0,1},
        {1,1,1,1,1,1,1,1,0}
    };
    for(unsigned i=0;i<sizeof(missing)/sizeof(missing[0]);i++)
        assert(!KBFixtureKeyboardReady(missing[i]));
    return 0;
}
"""
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)
            (path/'readiness.c').write_text(source)
            subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror','-I',str(ROOT/'keyboard-bar'),
                            str(path/'readiness.c'),'-o',str(path/'readiness')],check=True)
            subprocess.run([str(path/'readiness')],check=True)

    def test_live_keyboard_wait_not_notification_or_sleep_and_single_bounded_retry(self):
        phase=FIXTURE.split('- (void)keyboardPhase:',1)[1].split('- (void)measureKeyboard:',1)[0]
        for signal in ['UIApplicationStateActive','UISceneActivationStateForegroundActive',
                       'tv.isFirstResponder','KBActiveField==tv','tv.inputAccessoryView==KBShared',
                       'keyboardWindow!=me.window','CGRectIntersection(liveBar,screen)',
                       'CGRectIntersection(KBKeyboardScreenFrame,screen)','!KBSuspended']:
            self.assertIn(signal,phase)
        self.assertIn('BOOL ready=KBFixtureKeyboardReady(state)',phase)
        self.assertIn('consecutiveReady=ready?consecutiveReady+1:0',phase)
        self.assertIn('shown:consecutiveReady>=2',phase)
        self.assertNotIn('if(!shown',phase)
        self.assertEqual(phase.count('retried=YES'),1)
        self.assertIn('!ready&&!retried&&[deadline timeIntervalSinceNow]<3',phase)
        self.assertIn('dateWithTimeIntervalSinceNow:6',phase)
        self.assertNotIn('dispatch_after',phase)
        self.assertNotIn('postNotification',phase)
        self.assertIn('CHECK(shown)',FIXTURE)
        self.assertIn('FileProtectionObservation.json readiness-single.json readiness-double.json; do',SHELL)

    def test_all_prior_assertion_expressions_preserved(self):
        previous = subprocess.check_output(['git', 'show', '18fe658a5f894f8b5d7d63ab1e38f1820811af53:keyboard-bar/Tests.m'], cwd=ROOT, text=True)
        def expressions(source):
            source = '\n'.join(line for line in source.splitlines() if not line.startswith('#define'))
            return Counter(re.findall(r'CHECK\((.*?)\);', source, re.S))
        self.assertFalse(expressions(previous) - expressions(FIXTURE))

    def test_balanced_background_before_next_session_without_removing_checks(self):
        hold = FIXTURE.split('- (void)holdStep:', 1)[1].split('- (void)remainingChecks:', 1)[0]
        self.assertIn('if(i==3)[KBController background:nil];', hold)
        self.assertIn('if(i==3){[KBController foreground:nil];CHECK(!KBSuspended);}', hold)
        self.assertLess(hold.index('CHECK(!timer.valid)'), hold.index('[KBController foreground:nil]'))
        self.assertLess(hold.index('[KBController foreground:nil]'), hold.index('[field resignFirstResponder]'))
        for event in ['UIGestureRecognizerStateEnded', 'UIGestureRecognizerStateCancelled', 'keyboardHidden:nil',
                      'background:nil', 'willMoveToWindow:nil', '[KBShared reload]', 'detach:field']:
            self.assertIn(event, hold)
        self.assertIn('CHECK([KBShared valueForKey:@"repeat"]==nil)', hold)

    def test_failed_geometry_remains_failed_but_serializable(self):
        self.assertIn('return isfinite(value)?@(value):NSNull.null;', FIXTURE)
        self.assertIn('CHECK(!CGRectIsNull(K)&&K.size.height>100&&K.origin.y<win.screen.bounds.size.height)', FIXTURE)
        self.assertIn('@"targetKeyboardTop":KBFixtureNumber(target)', FIXTURE)
        self.assertIn('Result serialization failed:', FIXTURE)
        self.assertIn('@"passed":@NO,@"scope":@"UIKit fixture result serialization failure"', FIXTURE)

    def test_screenshot_ack_exceeds_command_deadline_and_monitor_never_samples(self):
        self.assertIn('dateWithTimeIntervalSinceNow:75', FIXTURE)
        self.assertIn('timeout=60', MONITOR)
        self.assertNotIn('/usr/bin/sample', MONITOR)
        compile(MONITOR, '<actual screenshot monitor>', 'exec')
        ast.parse(MONITOR)

    def run_protocol(self, passed):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            docs = root / 'Documents'; docs.mkdir()
            out = root / 'out'; out.mkdir()
            result = docs / 'KeyboardBarTests.json'
            calls = []
            for name in ('single', 'double'):
                (docs / ('shot-%s.ready' % name)).write_text('ready')
            def screenshot(args, **kw):
                self.assertEqual(args[:5], ['xcrun', 'simctl', 'io', 'booted', 'screenshot'])
                self.assertEqual(kw['timeout'], 60)
                Path(args[-1]).write_bytes(b'PNG-PROTOCOL-TEST' * 1024)
                calls.append(args[-1])
                if len(calls) == 2:
                    result.write_text(json.dumps({'passed': passed, 'failures': [] if passed else ['actual failure'], 'checks': 117}))
            tick = iter([0, 0, 1, 2, 3])
            with patch.object(sys, 'argv', ['monitor', str(result), '123', str(out)]), \
                 patch('subprocess.run', side_effect=screenshot), patch('os.kill'), \
                 patch('time.monotonic', side_effect=lambda: next(tick)), patch('time.sleep'):
                exec(compile(MONITOR, '<actual screenshot monitor>', 'exec'), {})
            self.assertEqual(len(calls), 2)
            for name in ('single', 'double'):
                self.assertEqual((docs / ('shot-%s.done' % name)).read_text(), 'done')

    def test_timed_out_or_failed_capture_never_acknowledged_even_if_png_exists(self):
        for failure in (subprocess.TimeoutExpired(["simctl"], 60),
                        subprocess.CalledProcessError(1, ["simctl"])):
            with self.subTest(failure=type(failure).__name__), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                docs = root / 'Documents'; docs.mkdir()
                out = root / 'out'; out.mkdir()
                result = docs / 'KeyboardBarTests.json'
                (docs / 'shot-single.ready').write_text('ready')
                def screenshot(args, **kw):
                    Path(args[-1]).write_bytes(b'PARTIAL-CAPTURE' * 1024)
                    raise failure
                with patch.object(sys, 'argv', ['monitor', str(result), '123', str(out)]), \
                     patch('subprocess.run', side_effect=screenshot), patch('os.kill'):
                    with self.assertRaises(type(failure)):
                        exec(compile(MONITOR, '<actual screenshot monitor>', 'exec'), {})
                self.assertFalse((docs / 'shot-single.done').exists())
                self.assertFalse((docs / 'shot-double.done').exists())

    def test_actual_host_protocol_two_screenshots(self):
        self.run_protocol(True)

    def test_actual_host_protocol_never_turns_failure_green(self):
        with self.assertRaises(AssertionError):
            self.run_protocol(False)

    def test_screenshot_phases_restore_complete_layout_after_negative_configuration(self):
        phase = FIXTURE.split('- (void)keyboardPhase:', 1)[1].split('- (void)measureKeyboard:', 1)[0]
        for setting in ['KBPrefs()[@"enabled"]=@YES', 'KBPrefs()[@"mode"]=@"both"',
                        'KBPrefs()[@"emojiEnabled"]=@YES', 'KBPrefs()[@"chosen"]=@[@"😀",@"❤️"]',
                        'KBPrefs()[@"enabledTools"]=KBToolKeys()']:
            self.assertIn(setting, phase)
            self.assertLess(phase.index(setting), phase.index('[KBShared reload]'))
        for guard in ['CHECK(emoji.hidden==(mode==0))',
                      'CHECK(mode==0||emojis.arrangedSubviews.count==2)',
                      'KBRowsHeight(KBRowHeight,mode!=0)']:
            self.assertIn(guard, FIXTURE)

    def run_intro_setup(self, read_value='1', write_status=0):
        prep = SHELL.split('# Fresh simulators can present QuickPath', 1)[1].split('\nfi', 1)[0]
        prep = '# Fresh simulators can present QuickPath' + prep
        # Exercise the real shell block with a fake command boundary, no Apple SDK.
        stub = '''set -euo pipefail
to(){
 test "$1" = 20
 shift
 if [ "$6" = write ]; then
   test "$7" = com.apple.keyboard.preferences
   test "$9" = -bool
   test "${10}" = YES
   return ''' + str(write_status) + '''
 fi
 test "$6" = read
 printf '%s\\n' "''' + read_value + '''"
}
'''
        return subprocess.run(['bash', '-c', stub + prep], text=True, capture_output=True)

    def run_offline_setup(self, directory, device, initial=None, fail_replace=False):
        prep = SHELL.split("<<'PYINTRO'\n", 1)[1].split("\nPYINTRO", 1)[0]
        data = Path(directory)/"Library/Developer/CoreSimulator/Devices"/device/"data"
        data.mkdir(parents=True)
        path = data/"Library/Preferences/com.apple.keyboard.preferences.plist"
        if initial is not None:
            path.parent.mkdir(parents=True)
            path.write_bytes(plistlib.dumps(initial))
        with patch.dict(os.environ, {"HOME": str(directory)}), \
             patch.object(sys, 'argv', ['offline-preparation', device]):
            if fail_replace:
                with patch('os.replace', side_effect=PermissionError('test')):
                    exec(compile(prep, '<actual offline preparation>', 'exec'), {})
            else:
                exec(compile(prep, '<actual offline preparation>', 'exec'), {})
        return plistlib.loads(path.read_bytes())

    def test_offline_setup_preserves_unrelated_preferences_and_sets_intro_flags(self):
        device = 'BEB0C3A5-7D46-4D50-B4C6-777F0A79718D'
        for initial in (None, {"UnrelatedKeyboardPreference": "unchanged", "MultilingualKeyboardTip": False}):
            with self.subTest(initial=initial), tempfile.TemporaryDirectory() as directory:
                actual = self.run_offline_setup(directory, device, initial)
                for key in ("DidShowContinuousPathIntroduction", "DidShowGestureKeyboardIntroduction", "MultilingualKeyboardTip"):
                    self.assertIs(actual[key], True)
                if initial:
                    self.assertEqual(actual["UnrelatedKeyboardPreference"], "unchanged")

    def test_offline_setup_rejects_invalid_device_and_failed_write(self):
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(AssertionError):
                self.run_offline_setup(directory, 'not-a-device')
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(PermissionError):
                self.run_offline_setup(directory, 'BEB0C3A5-7D46-4D50-B4C6-777F0A79718D', fail_replace=True)

    def test_offline_preparation_runs_shutdown_and_readback_before_boot(self):
        dedicated = SHELL.split('if [ -n "${MIRSA_FIXTURE_DEVICE:-}" ]; then', 1)[1].split('\nelse', 1)[0]
        self.assertNotIn('simctl spawn', dedicated)
        self.assertLess(dedicated.index('to 30 xcrun simctl shutdown'), dedicated.index("<<'PYINTRO'"))
        self.assertLess(dedicated.index('d["state"]=="Shutdown"'), dedicated.index("<<'PYINTRO'"))
        self.assertLess(dedicated.index('assert actual==value'), dedicated.index('to 45 xcrun simctl boot'))
        self.assertIn('to 420 xcrun simctl bootstatus', dedicated)
        self.assertIn('to 120 xcrun simctl launch', SHELL)

    def test_simulator_intros_prepared_and_read_back_before_install(self):
        self.assertLess(SHELL.index('for key in DidShowContinuousPathIntroduction'),
                        SHELL.index('to 420 xcrun simctl install'))
        result = self.run_intro_setup()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_simulator_intro_write_or_readback_failure_stops_fixture(self):
        self.assertNotEqual(self.run_intro_setup(read_value='0').returncode, 0)
        self.assertNotEqual(self.run_intro_setup(write_status=3).returncode, 0)


if __name__ == '__main__':
    unittest.main()
