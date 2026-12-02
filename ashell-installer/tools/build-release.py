#!/usr/bin/env python3
"""Reproducible local ZIP + SHA-pinned bootstrap. NEVER uploads or publishes."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import urllib.request
from urllib.parse import urlsplit
import zipfile

SRP_SHA = "35aa8af053285a35683eb37182dcb2e46dbd85c7075d28e139f200d6bf16ea43"
SIX_SHA = "4721f391ed90541fddacab5acf947aa0d3dc7d27b2e1e8eda2be8970586c3274"

def build(root, output, archive_url, bootstrap_url=None):
    u=urlsplit(archive_url)
    if u.scheme!="https" or not u.hostname or u.username or u.password or u.fragment or u.query or any(c in archive_url for c in '\n\r"'):
        raise ValueError("Expected a plain future HTTPS ZIP URL")
    # The bootstrap and the ZIP can land in different commits (the ZIP is
    # pushed by hand, the bootstrap by the snapshot tool): the bootstrap
    # URL may point at the head where the correct bootstrap.py lives,
    # while the ZIP URL points at the head where the ZIP lives. When no
    # separate bootstrap URL is given, it is derived from the archive
    # URL as before.
    if bootstrap_url is None:
        bootstrap_url = archive_url.rsplit("/",1)[0]+"/bootstrap.py"
    else:
        b=urlsplit(bootstrap_url)
        if b.scheme!="https" or not b.hostname or b.username or b.password or b.fragment or b.query or any(c in bootstrap_url for c in '\n\r"'):
            raise ValueError("Expected a plain future HTTPS bootstrap URL")
    output.mkdir(parents=True,exist_ok=True)
    meta=json.load(urllib.request.urlopen("https://pypi.org/pypi/srp/1.0.22/json",timeout=30))
    entry=next(x for x in meta["urls"] if x["filename"]=="srp-1.0.22-py3-none-any.whl")
    wheel=urllib.request.urlopen(entry["url"],timeout=30).read(1024**2)
    if hashlib.sha256(wheel).hexdigest()!=SRP_SHA: raise ValueError("SRP upstream wheel changed")
    members={}
    for directory in ("mirsa_ashell",):
        for p in (root/directory).rglob("*"):
            if p.is_file() and not p.is_symlink() and "__pycache__" not in p.parts and p.suffix!=".pyc":
                members[p.relative_to(root).as_posix()]=p.read_bytes()
    for name in ("README.md","HANDOFF.md","API_CONTRACT.md","THIRD_PARTY.md","SECURITY.md"):
        members[name]=(root/name).read_bytes()
    with zipfile.ZipFile(io.BytesIO(wheel)) as z:
        for n in z.namelist():
            if n.startswith("srp/") and n.endswith(".py") and not n.endswith("/_ctsrp.py"):
                members[n]=z.read(n)
            elif n.endswith("/LICENSE"):
                members["licenses/srp-MIT.txt"]=z.read(n)
    if "licenses/srp-MIT.txt" not in members: raise ValueError("Missing SRP license")
    six_url = "https://files.pythonhosted.org/packages/b7/ce/149a00dd41f10bc29e5921b496af8b574d8413afcd5e30dfa0ed46c2cc5e/six-1.17.0-py2.py3-none-any.whl"
    six_wheel=urllib.request.urlopen(six_url,timeout=30).read(1024**2)
    if hashlib.sha256(six_wheel).hexdigest()!=SIX_SHA: raise ValueError("six wheel changed")
    with zipfile.ZipFile(io.BytesIO(six_wheel)) as z:
        members["six.py"]=z.read("six.py")
        license_name=next(n for n in z.namelist() if n.endswith("/LICENSE"))
        members["licenses/six-MIT.txt"]=z.read(license_name)
    manifest={k:hashlib.sha256(v).hexdigest() for k,v in sorted(members.items())}
    members["MANIFEST.json"]=json.dumps(manifest,sort_keys=True,indent=2).encode()
    archive=output/"Mirsa-aShell.zip"
    with zipfile.ZipFile(archive,"w",compression=zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for n,b in sorted(members.items()):
            i=zipfile.ZipInfo(n,(2026,1,1,0,0,0));i.external_attr=0o100600<<16;i.compress_type=zipfile.ZIP_DEFLATED
            z.writestr(i,b,compresslevel=9)
    digest=hashlib.sha256(archive.read_bytes()).hexdigest()
    (output/"SHA256SUMS").write_text(digest+"  Mirsa-aShell.zip\n")
    bootstrap=(root/"bootstrap.py").read_bytes()
    (output/"bootstrap.py").write_bytes(bootstrap)
    bootstrap_digest=hashlib.sha256(bootstrap).hexdigest()
    template=(root/"bootstrap.sh.in").read_text()
    head=urlsplit(archive_url).path.split("/")[3]
    (output/"install.sh").write_text(template.replace("@ARCHIVE_URL@",archive_url).replace("@ARCHIVE_SHA256@",digest).replace("@BOOTSTRAP_URL@",bootstrap_url).replace("@BOOTSTRAP_SHA256@",bootstrap_digest).replace("@HEAD@",head))
    print(json.dumps({"archive":str(archive),"sha256":digest,"published":False}))
    return archive,digest

if __name__=="__main__":
    p=argparse.ArgumentParser();p.add_argument("--archive-url",required=True,help="Future URL, not contacted or published")
    p.add_argument("--bootstrap-url",default=None,help="Future bootstrap.py URL (defaults to the archive URL's directory); use when the correct bootstrap.py lives at another head")
    p.add_argument("--output",type=Path,default=Path("dist"));a=p.parse_args()
    build(Path(__file__).resolve().parent.parent,a.output,a.archive_url,a.bootstrap_url)
