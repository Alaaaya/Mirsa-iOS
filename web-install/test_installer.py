import hashlib,json,os,pathlib,plistlib,subprocess,tempfile,unittest,zipfile
SCRIPT=pathlib.Path(__file__).with_name("install.sh")
class InstallerTests(unittest.TestCase):
    def run_case(self,change=None,bundle="com.alaa.mirsa",unsafe=False):
        with tempfile.TemporaryDirectory() as d:
            p=pathlib.Path(d); (p/"bin").mkdir()
            ipa=p/"fixture.ipa"
            with zipfile.ZipFile(ipa,"w") as z:
                z.writestr("Payload/Mirsa.app/Info.plist",plistlib.dumps({"CFBundleIdentifier":bundle}))
                if unsafe:z.writestr("../escape","bad")
            release={"tag_name":"fixture","assets":[{"name":"Mirsa.ipa","digest":"sha256:"+hashlib.sha256(ipa.read_bytes()).hexdigest(),"browser_download_url":"https://github.com/Alaaaya/Mirsa-iOS/releases/download/test/Mirsa.ipa"}]}
            if change: change(release)
            (p/"release.json").write_text(json.dumps(release))
            mock=p/"bin/curl"
            mock.write_text('#!/usr/bin/env python3\nimport os,pathlib,shutil,sys\na=sys.argv;out=a[a.index("--output")+1];root=pathlib.Path(os.environ["FIXTURE"]);shutil.copyfile(root/("release.json" if "api.github.com" in a[-1] else "fixture.ipa"),out)\n')
            mock.chmod(0o700)
            env=dict(os.environ,HOME=str(p/"home"),FIXTURE=d,PATH=str(p/"bin")+":"+os.environ["PATH"])
            result=subprocess.run(["sh",str(SCRIPT),"--prepare"],env=env,text=True,capture_output=True)
            self.assertFalse(list((p/"home/.mirsa-web-install").glob("run.*")))
            return result
    def test_refresh_blocked_before_network(self):
        r=subprocess.run(["sh",str(SCRIPT),"--refresh"],env={"PATH":"/usr/bin:/bin"},capture_output=True,text=True)
        self.assertEqual(r.returncode,78)
        self.assertIn("Nothing downloaded",r.stderr)
    def test_install_blocked_before_network(self):
        r=subprocess.run(["sh",str(SCRIPT)],env={"PATH":"/usr/bin:/bin"},capture_output=True,text=True)
        self.assertEqual(r.returncode,78)
    def test_valid(self): self.assertEqual(self.run_case().returncode,0)
    def test_wrong_bundle(self): self.assertNotEqual(self.run_case(bundle="bad").returncode,0)
    def test_traversal(self): self.assertNotEqual(self.run_case(unsafe=True).returncode,0)
    def test_no_digest(self): self.assertNotEqual(self.run_case(lambda x:x["assets"][0].pop("digest")).returncode,0)
    def test_bad_digest(self): self.assertNotEqual(self.run_case(lambda x:x["assets"][0].update(digest="sha256:"+"0"*64)).returncode,0)
    def test_wrong_host(self): self.assertNotEqual(self.run_case(lambda x:x["assets"][0].update(browser_download_url="https://evil.test/Mirsa.ipa")).returncode,0)
    def test_draft(self): self.assertNotEqual(self.run_case(lambda x:x.update(draft=True)).returncode,0)
    def test_duplicate(self): self.assertNotEqual(self.run_case(lambda x:x["assets"].append(x["assets"][0])).returncode,0)
if __name__=="__main__": unittest.main()
