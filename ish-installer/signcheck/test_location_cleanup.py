from pathlib import Path
import json,os,subprocess,tempfile,unittest
launcher=Path(__file__).resolve().parent/'live/install.sh'
block=launcher.read_text().split('# BEGIN LOCATION KEEPALIVE\n')[1].split('# END LOCATION KEEPALIVE')[0]
class ShellCleanup(unittest.TestCase):
 def case(self,present=True,cat_status=None,exit_code=0,signal=None):
  with tempfile.TemporaryDirectory() as d:
   root=Path(d);work=root/'work';work.mkdir();dev=root/'location'
   if present:dev.touch()
   bindir=root/'bin';bindir.mkdir();trace=root/'trace';other=subprocess.Popen(['cat'],stdin=subprocess.PIPE,stdout=subprocess.DEVNULL)
   try:
    stub=bindir/'cat'
    stub.write_text('#!/bin/sh\n'+('exit '+str(cat_status)+'\n' if cat_status is not None else "exec /usr/bin/cat '"+str(root/'fifo')+"'\n"));stub.chmod(0o755)
    if cat_status is None:os.mkfifo(root/'fifo')
    code='''set -eu
work="$TEST_WORK"
kill() { printf '%s\\n' "$1" >> "$TEST_TRACE"; command kill "$@"; }
'''+block.replace('/dev/location',str(dev))+'''
printf '%s\\n' "${location_pid:-none}" > "$TEST_PID"
'''
    if signal:code+='kill -'+signal+' $$\n'
    else:code+='exit '+str(exit_code)+'\n'
    env=dict(os.environ,PATH=str(bindir)+':/usr/bin:/bin',TEST_WORK=str(work),TEST_TRACE=str(trace),TEST_PID=str(root/'pid'))
    result=subprocess.run(['/bin/sh','-c',code],env=env,capture_output=True,timeout=10)
    self.assertFalse(work.exists());self.assertIsNone(other.poll())
    pid=(root/'pid').read_text().strip();kills=trace.read_text().splitlines() if trace.exists() else []
    self.assertNotIn(str(other.pid),kills)
    childkills=[x for x in kills if x.isdigit()]
    self.assertEqual(childkills,[] if not present else [pid])
    if present:self.assertIn('مو مضمون',result.stdout.decode())
    else:self.assertNotIn('إذن الموقع',result.stdout.decode())
    self.assertEqual(result.returncode,{'HUP':129,'INT':130,'TERM':143}[signal] if signal else exit_code)
   finally:
    other.terminate();other.communicate(timeout=5)
 def test_absent(self):self.case(False)
 def test_tracked_child_normal_exit(self):self.case()
 def test_original_exit_status_and_work_cleanup(self):self.case(exit_code=7)
 def test_cat_read_failure(self):self.case(cat_status=1)
 def test_cat_start_failure(self):self.case(cat_status=127)
 def test_hup_cleanup(self):self.case(signal='HUP')
 def test_int_cleanup(self):self.case(signal='INT')
 def test_term_cleanup(self):self.case(signal='TERM')
unittest.main(verbosity=2)
