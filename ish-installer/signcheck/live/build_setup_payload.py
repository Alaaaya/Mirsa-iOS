"""Deterministic offline packaging. Does not build, download, authenticate or run helpers."""
from pathlib import Path
import gzip,hashlib,io,json,tarfile
def build(root):
 root=Path(root)
 names={p.name for p in root.iterdir() if p.is_file() and
        (p.suffix in (".py",".json") or p.name in
         ("README.md","mirsa-test-install-i386","testapp-unsigned.ipa","mirsa-update-unsigned.ipa","Mirsa-Setup.ipa"))}
 names.update(p.relative_to(root).as_posix() for p in (root/"vendor").rglob("*")
              if p.is_file() and "__pycache__" not in p.parts and p.suffix!=".pyc")
 for name in ("run_setup.py","setup_secure_transfer.py","verify_setup_artifact.py","setup-source-376f723.json","Mirsa-Setup.ipa"):
  if name not in names:raise RuntimeError("Missing Setup payload member")
 for pin in json.loads((root/"vendor-pins.json").read_text())["files"]:
  if hashlib.sha256((root/pin["path"]).read_bytes()).hexdigest()!=pin["sha256"]:
   raise RuntimeError("Payload pin mismatch")
 digest=hashlib.sha256((root/"Mirsa-Setup.ipa").read_bytes()).hexdigest()
 if digest!="c35274150a981641257f404d48457d2b28202e8c52f90b4af24dee52b7908e06":
  raise RuntimeError("Reviewed Setup IPA mismatch")
 out=io.BytesIO()
 with gzip.GzipFile(fileobj=out,mode="wb",mtime=0,filename="") as gz:
  with tarfile.open(fileobj=gz,mode="w") as archive:
   for name in sorted(names):
    data=(root/name).read_bytes();info=tarfile.TarInfo(name);info.size=len(data)
    info.mode=0o755 if name=="mirsa-test-install-i386" else 0o644
    info.uid=info.gid=info.mtime=0;archive.addfile(info,io.BytesIO(data))
 target=root/"MirsaSigncheck-iSH.tar.gz";target.write_bytes(out.getvalue())
 print(json.dumps(dict(archive_sha256=hashlib.sha256(out.getvalue()).hexdigest(),bytes=len(out.getvalue()),files=len(names))))
if __name__=="__main__":build(Path(__file__).resolve().parent)
