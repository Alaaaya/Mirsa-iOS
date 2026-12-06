"""Approved manual Kat speech queue bridge. No provider invocation or daemon."""
import argparse,base64,fcntl,hashlib,importlib.util,json,math,os,pathlib,resource,shutil,stat,subprocess,sys,tempfile,time,uuid,urllib.error
os.umask(0o077)
ROOT=pathlib.Path('/home/kit/.local/share/mirsa-tts-cli')
def safe_root():
 ROOT.mkdir(mode=0o700,parents=True,exist_ok=True)
 st=ROOT.lstat()
 if not stat.S_ISDIR(st.st_mode) or st.st_uid!=os.getuid() or st.st_mode&0o077:raise ValueError('private_root_required')
def atomic(path,value):
 temp=path.with_suffix('.tmp');fd=os.open(temp,os.O_WRONLY|os.O_CREAT|os.O_TRUNC|os.O_NOFOLLOW,0o600)
 with os.fdopen(fd,'w') as out:json.dump(value,out,ensure_ascii=False);out.flush();os.fsync(out.fileno())
 os.replace(temp,path)
def identity(value):
 if not isinstance(value,str) or str(uuid.UUID(value))!=value:raise ValueError('invalid_id')
 return value
def bridge():
 s=importlib.util.spec_from_file_location('existing_speech_bridge','/home/kit/mirsa-reviewed-tts22/tts_worker.py');m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
B=None
def operator(body):
 global B
 if B is None:B=bridge()
 return B.operator(body)
def bounded_process():
 resource.setrlimit(resource.RLIMIT_CPU,(25,25));resource.setrlimit(resource.RLIMIT_AS,(768*1024*1024,768*1024*1024));resource.setrlimit(resource.RLIMIT_FSIZE,(8*1024*1024,8*1024*1024));resource.setrlimit(resource.RLIMIT_NOFILE,(64,64))
def command(args):
 return subprocess.run(args,check=True,timeout=35,stdout=subprocess.PIPE,stderr=subprocess.PIPE,preexec_fn=bounded_process).stdout
def probe(path):
 return json.loads(command(['/usr/bin/ffprobe','-v','error','-protocol_whitelist','file,pipe','-show_streams','-show_format','-of','json',str(path)]))
def copy_input(path,dest):
 fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
 with os.fdopen(fd,'rb') as src:
  st=os.fstat(src.fileno())
  if not stat.S_ISREG(st.st_mode) or not 32<=st.st_size<=16*1024*1024:raise ValueError('invalid_input_file')
  data=src.read(16*1024*1024+1)
 if not 32<=len(data)<=16*1024*1024:raise ValueError('input_size')
 wav=data[:4] in (b'RIFF',b'RF64') and data[8:12]==b'WAVE'
 mp3=data[:3]==b'ID3' or (data[0]==255 and data[1]&224==224)
 if not(wav or mp3):raise ValueError('wav_or_mp3_required')
 dest.write_bytes(data);dest.chmod(0o600)
 return hashlib.sha256(data).hexdigest(),('wav' if wav else 'mp3')
def convert(source,kind,dest,target):
 p=probe(source);streams=p.get('streams',[])
 if len(streams)!=1 or streams[0].get('codec_type')!='audio':raise ValueError('one_audio_stream_required')
 seconds=float(p['format']['duration'])
 if not math.isfinite(seconds) or not 0<seconds<=target/1000:raise ValueError('target_duration_exceeded')
 command(['/usr/bin/ffmpeg','-nostdin','-v','error','-y','-threads','1','-protocol_whitelist','file,pipe','-f',kind,'-i',str(source),'-map','0:a:0','-vn','-sn','-dn','-ac','1','-ar','24000','-c:a','aac','-b:a','64k','-movflags','+faststart',str(dest)])
 p=probe(dest);raw=dest.read_bytes();ms=math.ceil(float(p['format']['duration'])*1000);s=p['streams']
 if len(s)!=1 or s[0].get('codec_name')!='aac' or not 1<=ms<=min(target,60000) or not 32<=len(raw)<=5242880 or raw[4:8]!=b'ftyp':raise ValueError('invalid_converted_audio')
 return raw,ms

def pending():
 worker=ROOT/'worker.json'
 if worker.exists():lease=identity(json.loads(worker.read_text())['lease'])
 else:lease=str(uuid.uuid4());atomic(worker,{'lease':lease})
 for p in ROOT.glob('job-*'):
  if not p.is_dir() or p.is_symlink():continue
  try:
   m=json.loads((p/('job.json' if (p/'job.json').exists() else 'receipt.json')).read_text());expires=__import__('datetime').datetime.fromisoformat(m['expires_at'].replace('Z','+00:00')).timestamp()
   if expires+60<time.time():shutil.rmtree(p)
  except (OSError,ValueError,KeyError,TypeError,AttributeError):pass
 result=operator({'action':'chat-operator-sound-pending','lease':lease});rows=result.get('jobs')
 if not isinstance(rows,list) or len(rows)>2:raise ValueError('invalid_pending_response')
 public=[]
 for j in rows:
  identity(j['id']);identity(j['thread_id'])
  if j['request_id']!=j['id'] or j['lease']!=lease or j['status']!='generating' or not isinstance(j['text'],str) or not 1<=j['target_ms']<=60000:raise ValueError('pending_scope')
  directory=ROOT/('job-'+j['id']);directory.mkdir(mode=0o700,exist_ok=True)
  if directory.is_symlink():raise ValueError('unsafe_job_path')
  atomic(directory/'job.json',j)
  public.append({'id':j['id'],'text':j['text'],'lang':'auto','maxSeconds':j['target_ms']/1000})
 return public

def fail(job_id):
 identity(job_id);directory=ROOT/('job-'+job_id);j=json.loads((directory/'job.json').read_text())
 if j['id']!=job_id:raise ValueError('cached_scope')
 result=operator({'action':'chat-operator-sound-fail','id':job_id,'threadID':j['thread_id'],'lease':j['lease']})
 if result.get('failed') is not True:raise ValueError('terminal_not_confirmed')
 (directory/'prepared.json').unlink(missing_ok=True)
 return {'id':job_id,'status':'failed','terminalReviewRequired':True}

def submit(job_id,file):
 identity(job_id);directory=ROOT/('job-'+job_id)
 if not directory.is_dir() or directory.is_symlink():raise ValueError('pending_required')
 receipt=directory/'receipt.json'
 if receipt.exists():
  saved=json.loads(receipt.read_text());temp=directory/'input';sha,_=copy_input(file,temp);temp.unlink(missing_ok=True)
  if sha!=saved['inputSHA256']:raise ValueError('different_file_replay')
  read=operator({'action':'chat-operator-read','threadID':saved['threadID']})
  if not any(x['id']==job_id and x['status']=='ready' for x in read['soundVoice']['jobs']):raise ValueError('no_longer_ready')
  return saved['result']
 j=json.loads((directory/'job.json').read_text())
 if j['id']!=job_id:raise ValueError('cached_scope')
 prepared=directory/'prepared.json';source=directory/'input';dest=directory/'audio.m4a';source_sha,kind=copy_input(file,source)
 try:
  if prepared.exists():
   saved=json.loads(prepared.read_text())
   if saved['inputSHA256']!=source_sha:raise ValueError('different_file_replay')
   envelope=saved['envelope']
  else:
   renewed=operator({'action':'chat-operator-sound-claim','id':job_id,'threadID':j['thread_id'],'lease':j['lease']})
   if renewed.get('id')!=job_id or renewed.get('text')!=j['text'] or renewed.get('thread_id')!=j['thread_id']:raise ValueError('job_not_pending')
   read=operator({'action':'chat-operator-read','threadID':j['thread_id']})
   typed=next(x for x in read['soundVoice']['jobs'] if x['id']==job_id)
   request=next(x for x in read['context']['messages'] if x['id']==job_id and x['role']=='user')
   if typed['text']!=j['text'] or request['text']!=j['text']:raise ValueError('typed_text_scope')
   raw,ms=convert(source,kind,dest,j['target_ms'])
   audio={'action':'chat-operator-send-audio','id':str(uuid.uuid4()),'threadID':j['thread_id'],'requestMessageID':job_id,'requestedByUser':True,'requestEvidence':'Typed owned sound replacement request '+job_id,'reviewedText':j['text'],'contextSHA256':read['audioReplyContextSHA256'],'stateToken':read['context']['stateToken'],'voice':'Charon','provider':'kat','durationMS':ms,'sha256':hashlib.sha256(raw).hexdigest(),'base64':base64.b64encode(raw).decode('ascii')}
   envelope={'action':'chat-operator-sound-complete','id':job_id,'threadID':j['thread_id'],'lease':j['lease'],'audio':audio};atomic(prepared,{'inputSHA256':source_sha,'envelope':envelope})
  try:done=operator(envelope)
  except urllib.error.HTTPError as error:
   if error.code in (409,422):prepared.unlink(missing_ok=True)
   raise
  if done.get('id')!=job_id or done.get('status')!='ready':raise ValueError('completion_not_confirmed')
  result={'id':job_id,'status':'ready','sha256':envelope['audio']['sha256'],'durationMS':envelope['audio']['durationMS']}
  atomic(receipt,{'inputSHA256':source_sha,'threadID':j['thread_id'],'expires_at':j['expires_at'],'result':result})
  prepared.unlink(missing_ok=True);(directory/'job.json').unlink(missing_ok=True)
  return result
 finally:
  source.unlink(missing_ok=True);dest.unlink(missing_ok=True)

def main():
 safe_root();lock=os.open(ROOT/'cli.lock',os.O_WRONLY|os.O_CREAT|os.O_NOFOLLOW,0o600)
 with os.fdopen(lock,'w') as handle:
  fcntl.flock(handle,fcntl.LOCK_EX|fcntl.LOCK_NB)
  parser=argparse.ArgumentParser();parser.add_argument('mode',choices=['pending','submit']);parser.add_argument('id',nargs='?');parser.add_argument('file',nargs='?');parser.add_argument('--failed',action='store_true');args=parser.parse_args()
  if args.mode=='pending':
   if args.id or args.file or args.failed:raise ValueError('pending_takes_no_arguments')
   result=pending()
  else:
   if args.failed:
    if not args.id or args.file:raise ValueError('failed_requires_only_id')
    result=fail(args.id)
   else:
    if not args.id or not args.file:raise ValueError('submit_requires_id_and_file')
    result=submit(args.id,args.file)
  print(json.dumps(result,ensure_ascii=False))
if __name__=='__main__':
 try:main()
 except Exception as e:
  status=getattr(e,'code',None)
  print(json.dumps({'error':str(e) if isinstance(e,ValueError) else type(e).__name__,'httpStatus':status}),file=sys.stderr);sys.exit(1)
