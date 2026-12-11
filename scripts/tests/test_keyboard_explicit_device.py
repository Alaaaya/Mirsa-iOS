"""The actual shell boundary retains failures and names its selected simulator."""
from pathlib import Path
import subprocess
import sys
import unittest
ROOT=Path(__file__).resolve().parents[2]
SOURCE=(ROOT/'keyboard-bar/simulator-tests.sh').read_text()
HELPER=SOURCE.split("<<'PYTO'\n",1)[1].split('\nPYTO',1)[0]
class ExplicitDevice(unittest.TestCase):
    def run_command(self, seconds, code):
        return subprocess.run([sys.executable,'-c',HELPER,str(seconds),sys.executable,'-c',code],capture_output=True,text=True,timeout=3)
    def test_success_has_duration_and_unmodified_stdout(self):
        r=self.run_command(1,'print("container-path")')
        self.assertEqual(r.returncode,0)
        self.assertEqual(r.stdout,'container-path\n')
        self.assertIn('STAGE_END status=0 elapsed=',r.stderr)
    def test_failure_propagates_without_retry(self):
        r=self.run_command(1,'import sys; print("once"); sys.exit(7)')
        self.assertEqual(r.returncode,7)
        self.assertEqual(r.stdout,'once\n')
        self.assertIn('STAGE_END status=7 elapsed=',r.stderr)
    def test_timeout_remains_failure(self):
        r=self.run_command(.05,'import time; time.sleep(2)')
        self.assertEqual(r.returncode,124)
        self.assertIn('TIMEOUT',r.stderr)
    def test_selected_target_used_through_install_container_launch_capture(self):
        for command in ['install "$TARGET"','get_app_container "$TARGET"','terminate "$TARGET"']:
            self.assertIn(command,SOURCE)
        self.assertIn('"$TARGET" com.alaa.mirsa.keyboard.fixture)',SOURCE)
        self.assertIn("'io',os.environ.get('MIRSA_KEYBOARD_TARGET','booted'),'screenshot'",SOURCE)
        self.assertNotIn('get_app_container booted',SOURCE)
        self.assertIn('CONTAINER=$(to 20',SOURCE)
        self.assertIn('to 120 xcrun simctl launch',SOURCE)
        self.assertIn('timeout=60',SOURCE)
        self.assertIn('sleep 1320',SOURCE)
        self.assertEqual(SOURCE.count('simctl get_app_container'),1)
if __name__=='__main__':unittest.main()
