"""Actual existing speech transcode + staged consumer; operator/provider are isolated fixtures."""
import base64, hashlib, importlib.util, json
from pathlib import Path
import struct, tempfile, types, uuid
ROOT=Path(__file__).resolve().parent
def load(path,name):
 spec=importlib.util.spec_from_file_location(name,path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
consumer=load(ROOT/"sound_consumer.py","sound_consumer")
speech=load(Path("/home/kit/mirsa-reviewed-tts22/tts_worker.py"),"existing_speech")
tid,jid=str(uuid.uuid4()),str(uuid.uuid4())
calls=[];lost=[True];ready=[False];synth_calls=[0]
def operator(b):
 calls.append(b["action"])
 if b["action"]=="chat-operator-sound-claim":
  if ready[0]:return {"error":"not_pending"}
  return {"id":jid,"thread_id":tid,"request_id":jid,"text":"مرحبا","target_ms":60000}
 if b["action"]=="chat-operator-read":
  return {"soundVoice":{"jobs":[{"id":jid,"text":"مرحبا"}]},"context":{"messages":[{"id":jid,"role":"user","text":"مرحبا"}],"stateToken":"state"},"audioReplyContextSHA256":"a"*64}
 if b["action"]=="chat-operator-sound-complete":
  a=b["audio"];raw=base64.b64decode(a["base64"],validate=True)
  assert raw[4:8]==b"ftyp" and hashlib.sha256(raw).hexdigest()==a["sha256"]
  assert 1<=a["durationMS"]<=60000 and a["reviewedText"]=="مرحبا"
  ready[0]=True
  if lost[0]:
   lost[0]=False
   raise TimeoutError("simulated_lost_success_response")
  return {"id":jid,"status":"ready"}
 if b["action"]=="chat-operator-sound-fail":
  return {"failed":True}
 raise AssertionError("unexpected action")
def synthesize(text,voice,language):
 synth_calls[0]+=1
 assert text=="مرحبا" and voice=="Charon"
 # Synthetic PCM fixture only. Real production uses the existing provider path unchanged.
 pcm=struct.pack("<h",100)*24000
 return speech.synthesize(text,voice,language,gemini=lambda *_:(pcm,"audio/L16;rate=24000"))
bridge=types.SimpleNamespace(operator=operator,synthesize=synthesize)
with tempfile.TemporaryDirectory(prefix="mirsa-sound-consumer-test-") as tmp:
 prepared=Path(tmp)/"job.prepared.json"
 try:consumer.consume(bridge,tid,jid,prepared)
 except TimeoutError:pass
 else:raise AssertionError("must preserve uncertain commit")
 assert prepared.exists() and prepared.stat().st_mode&0o777==0o600
 result=consumer.consume(bridge,tid,jid,prepared)
 assert result=={"id":jid,"status":"ready"} and not prepared.exists()
 assert synth_calls[0]==1
 assert calls.count("chat-operator-sound-claim")==2
print("PASS actual speech ffmpeg/ffprobe, owned consumer payload, private durable retry and lost-response recovery without regeneration")
