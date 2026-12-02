#!/bin/sh
# HTTPS bootstrap, ZIP additionally SHA256-pinned. Not published by this branch.
set -eu
umask 077
python3 - <<'PYBOOT'
import hashlib, os, pathlib, shutil, stat, tempfile, urllib.request, zipfile, io, fcntl
URL = "https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/2b9a3571b3ec322c3543c8298ef6398827a47bab/ashell-installer/payload/Mirsa-aShell.zip"
DIGEST = "f0aa306499f87be7413c41d3b0be95e601d946241fbc7133823a41e0009635e4"
if "@" in URL or len(DIGEST) != 64:
    raise SystemExit("Unbuilt bootstrap template, no installation attempted")
if not URL.startswith("https://"):
    raise SystemExit("HTTPS archive required")
# Standard HTTPS certificate validation, then mandatory exact digest.
with urllib.request.urlopen(URL, timeout=60) as response:
    blob = response.read(20*1024*1024+1)
if len(blob) > 20*1024*1024 or hashlib.sha256(blob).hexdigest() != DIGEST:
    raise SystemExit("Mirsa archive SHA256 mismatch")
root = pathlib.Path.home().resolve() / "Documents" / ".mirsa-installer"
for p in [*reversed(root.parents), root]:
    if p.is_symlink(): raise SystemExit("Unsafe installer path")
root.mkdir(mode=0o700, parents=True, exist_ok=True)
if root.stat().st_mode & 0o077 or root.stat().st_uid != os.getuid():
    raise SystemExit("Installer directory is not private")
lockfd=os.open(root/".lock",os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
if os.fstat(lockfd).st_mode & 0o077:
    os.close(lockfd);raise SystemExit("Insecure installer lock")
try: fcntl.flock(lockfd,fcntl.LOCK_EX|fcntl.LOCK_NB)
except BlockingIOError:
    os.close(lockfd);raise SystemExit("Another Mirsa process is active")
staging = pathlib.Path(tempfile.mkdtemp(prefix=".bootstrap-", dir=root))
try:
    z = zipfile.ZipFile(io.BytesIO(blob)); seen=set(); total=0
    if len(z.infolist()) > 3000: raise SystemExit("Too many release archive entries")
    for e in z.infolist():
        n=e.filename; parts=n.rstrip("/").split("/")
        total+=e.file_size
        if not n or n.startswith("/") or "\\" in n or ":" in parts[0] or any(p in ("", ".", "..") for p in parts) or n.casefold() in seen:
            raise SystemExit("Unsafe release archive")
        seen.add(n.casefold())
        if total > 30*1024*1024 or stat.S_IFMT(e.external_attr >> 16) not in (0,stat.S_IFREG,stat.S_IFDIR) or e.flag_bits & 1:
            raise SystemExit("Unexpected release archive entry")
        p=staging/n
        if e.is_dir(): p.mkdir(mode=0o700,parents=True,exist_ok=True)
        else:
            p.parent.mkdir(mode=0o700,parents=True,exist_ok=True)
            fd=os.open(p,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
            with os.fdopen(fd,"wb") as f: f.write(z.read(e))
    if not (staging/"mirsa_ashell/__main__.py").is_file():
        raise SystemExit("Missing Mirsa launcher")
    binpath=pathlib.Path.home().resolve()/"Documents/bin"
    if binpath.is_symlink(): raise SystemExit("Unsafe bin path")
    binpath.mkdir(mode=0o700,parents=True,exist_ok=True)
    launcher=binpath/"mirsa"
    marker="# Mirsa a-Shell launcher"
    if launcher.is_symlink() or (launcher.exists() and marker not in launcher.read_text()):
        raise SystemExit("Existing mirsa command is not ours; refusing overwrite")
    app=root/"app"; old=root/".previous-app"
    if old.exists(): raise SystemExit("Previous update needs manual recovery")
    if app.is_symlink(): raise SystemExit("Unsafe app path")
    if app.exists(): app.rename(old)
    try:
        staging.rename(app)
        command="#!/usr/bin/env python3\n"+marker+"\nimport sys\nsys.path.insert(0,"+repr(str(app))+" )\nfrom mirsa_ashell.__main__ import main\nraise SystemExit(main())\n"
        fd,name=tempfile.mkstemp(prefix=".mirsa-",dir=binpath)
        with os.fdopen(fd,"w") as f: f.write(command)
        os.chmod(name,0o700);os.replace(name,launcher)
    except BaseException:
        if app.exists(): shutil.rmtree(app)
        if old.exists(): old.rename(app)
        raise
    if old.exists(): shutil.rmtree(old)
    print("Mirsa preparation build installed. Next time, just type mirsa")
    print("اكتب mirsa. هالنسخة للتحضير، مو مثبّت كامل.")
finally:
    if staging.exists(): shutil.rmtree(staging)
    os.close(lockfd)
PYBOOT
