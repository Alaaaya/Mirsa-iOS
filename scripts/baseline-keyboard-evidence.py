import hashlib,json,pathlib,os
p={'baseline': '1e14fa6b23ba554950d0623b13eabaff98c8f4a7', 'fixtureSource': 'b4478a0b2ed0651b977608a1a448ac88256ad3e5', 'sha256': {'keyboard-bar/Tests.m': '047d7be4987a2bffb9c53d852b4c14d49b13b053e0a11f69a16be46c79879f62', 'keyboard-bar/simulator-tests.sh': '98f990618cce6ab968050b64b82b532ce391539b6adb37ce2be8db542d15fd23', 'scripts/run-fixture-bounded.py': '7af5a02f7656352320aeb4981062ac66646c6dee6a989eb683db346e394e98a5', 'scripts/print-keyboard-fixture-diagnostics.py': '46e0e57bcf8573874aa6bff857fcd69b5e9832dda418785be621086c79055cae', '.github/workflows/final-bundle25.yml': '60b940820468748a413f2e1fbc75f0437e6b6d6cf880f0340484c6ae2d843fce'}, 'productionKeyboardSha256': '9a5dda612c823dbba1518a7541269fc5aa7ca30e238af57f9cd38e2c08c38839'}
for n,h in p["sha256"].items():
 assert hashlib.sha256(pathlib.Path(n).read_bytes()).hexdigest()==h,n
assert hashlib.sha256(pathlib.Path("keyboard-bar/KeyboardBar.m").read_bytes()).hexdigest()==p["productionKeyboardSha256"]
p["run"]=os.environ["GITHUB_RUN_ID"]
pathlib.Path("build/keyboard-fixture").mkdir(parents=True,exist_ok=True)
pathlib.Path("build/keyboard-fixture/baseline-source-proof.json").write_text(json.dumps(p,indent=2))
print(json.dumps(p,indent=2))
