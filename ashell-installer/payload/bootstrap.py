"""Private, SHA256-verified diagnostic package extraction. No stdin scripts."""
import hashlib, os, pathlib, shutil, stat, tempfile, zipfile, io, fcntl, sys
if len(sys.argv) != 3:
    raise SystemExit("Expected archive path and SHA256")
archive_path, DIGEST = sys.argv[1:]
if len(DIGEST) != 64 or any(c not in "0123456789abcdef" for c in DIGEST):
    raise SystemExit("Invalid archive SHA256")
print("Mirsa verifying downloaded archive...", flush=True)
with open(archive_path, "rb") as response:
    blob = response.read(20*1024*1024+1)
if len(blob) > 20*1024*1024 or hashlib.sha256(blob).hexdigest() != DIGEST:
    raise SystemExit("Mirsa archive SHA256 mismatch")
print("Mirsa extracting private preparation files...", flush=True)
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
