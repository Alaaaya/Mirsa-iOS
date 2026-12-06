"""Short-lived scheduled workflow ownership. No daemon, no text or credentials."""
import os,json,time,uuid,fcntl,pathlib,sys
os.umask(0o077)
root=pathlib.Path('/home/kit/.local/share/mirsa-tts-cli');root.mkdir(mode=0o700,parents=True,exist_ok=True)
mode,token=sys.argv[1:];assert str(uuid.UUID(token))==token and mode in ('acquire','owned','release')
fd=os.open(root/'poll-run.guard',os.O_WRONLY|os.O_CREAT|os.O_NOFOLLOW,0o600)
with os.fdopen(fd,'w') as lock:
 fcntl.flock(lock,fcntl.LOCK_EX);p=root/'poll-run.private.json';current=None
 try:
  with os.fdopen(os.open(p,os.O_RDONLY|os.O_NOFOLLOW)) as f:current=json.load(f)
 except FileNotFoundError:pass
 now=time.time();active=bool(current and isinstance(current.get('until'),(int,float)) and current['until']>now)
 if mode=='acquire':
  if active and current.get('token')!=token:sys.exit(3)
  if not active:
   tmp=p.with_suffix('.tmp');f=os.open(tmp,os.O_WRONLY|os.O_CREAT|os.O_TRUNC|os.O_NOFOLLOW,0o600)
   with os.fdopen(f,'w') as out:json.dump({'token':token,'until':now+600},out);out.flush();os.fsync(out.fileno())
   os.replace(tmp,p)
 elif mode=='owned':
  if not active or current.get('token')!=token:sys.exit(3)
 else:
  if current and current.get('token')!=token:sys.exit(3)
  p.unlink(missing_ok=True)
