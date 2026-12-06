// Install beside canonical chat modules, never run as a separate service.
import {signingSoundOnlineVoice} from './signing-sound-online-voice.mjs';
import {deviceAuth} from './precise.mjs';
import {unansweredCommittedHook} from './unanswered-hook.mjs';
import {botVoiceInput,botVoiceContextHash} from './bot-voice.mjs';
import {ownedContext} from './conversation-state.mjs';
import {contentSHA} from './fix-inbox.mjs';
import {AUDIO_BUCKET,voiceJSON} from './voice.mjs';
const uuid=x=>typeof x==='string'&&/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(x);
const ck=r=>{if(r.error)throw Error('sound_unavailable');return r.data;};
const rpc=async(db,name,args)=>ck(await db.rpc(name,args));
const mapped=r=>r&&({...r,targetDurationMS:r.target_ms,expiresAt:r.expires_at});
async function audioRow(db,j){
 if(!j?.audio_id)return null;
 return ck(await db.from('mirsa_bot_voice_replies').select('*').eq('id',j.audio_id).eq('thread_id',j.thread_id).eq('request_id',j.request_id).eq('user_id',j.user_id).eq('device',j.device).eq('status','ready').gt('expires_at',new Date().toISOString()).maybeSingle());
}
export function soundVoiceAdapters(db,uid){
 const owned=async(owner,id)=>{
  const j=await rpc(db,'mirsa_sound_voice_owned',{p_user:owner.user,p_device:owner.device,p_id:id,p_cancel:false});
  if(!j)return null;
  const r=mapped(j);
  if(r.status==='ready'){
   const a=await audioRow(db,j);if(!a)throw Error('sound_unavailable');
   Object.assign(r,{size:a.size,mime:a.mime,durationMS:a.duration_ms,sha256:a.sha256});
  }
  return r;
 };
 return {
  consumerProtocol:'mirsa-owned-sound-speech-v1',
  authenticate:async req=>{const device=await deviceAuth(req,uid,db,false);return device?{user:uid,device}:null;},
  reserveOriginal:async(owner,b)=>{
   const r=await rpc(db,'mirsa_sound_voice_reserve',{p_user:owner.user,p_device:owner.device,p_id:b.id,p_text:b.text,p_target:b.targetDurationMS,p_format:b.format});
   if(r.error)return r;
   return {row:await owned(owner,b.id),replayed:r.replayed};
  },
  wakeOriginal:j=>unansweredCommittedHook(db,{id:j.request_id,thread_id:j.thread_id,user_id:j.user_id,device:j.device}),
  ownedJob:owned,
  cancelOwned:async(owner,id)=>mapped(await rpc(db,'mirsa_sound_voice_owned',{p_user:owner.user,p_device:owner.device,p_id:id,p_cancel:true})),
  ownedAudio:async(owner,id)=>{
   const j=await owned(owner,id);if(j?.status!=='ready')throw Error('not_ready');
   const a=await audioRow(db,j);if(!a)throw Error('not_ready');
   // Canonical server-generated storage key only, not client-selected paths.
   if(a.object_key!==owner.user+'/'+owner.device+'/bot-'+a.id)throw Error('sound_scope');
   const got=await db.storage.from(AUDIO_BUCKET).download(a.object_key);
   if(got.error)throw Error('sound_unavailable');return new Uint8Array(await got.data.arrayBuffer());
  }
 };
}
export async function soundVoiceCleanup(db){
 const candidates=await rpc(db,'mirsa_sound_voice_cleanup_candidates',{});
 let removed=0;
 for(const j of candidates){
  if(!uuid(j.id)||!uuid(j.user_id)||!uuid(j.device)||!j.object_key.startsWith(j.user_id+'/'+j.device+'/bot-'))throw Error('cleanup_scope');
  const r=await db.storage.from(AUDIO_BUCKET).remove([j.object_key]);
  if(r.error)continue;
  ck(await db.from('mirsa_sound_voice_jobs').update({audio_purged_at:new Date().toISOString()}).eq('id',j.id).eq('user_id',j.user_id).eq('device',j.device));
  removed++;
 }
 // Keep canonical ready metadata and historical answer projection. Only expired blobs are removed.
 return removed;
}
export function soundVoiceApp(req,db,uid,body){return signingSoundOnlineVoice(soundVoiceAdapters(db,uid))(req,body);}
export const SOUND_OPERATOR_ACTIONS=new Set(['chat-operator-sound-pending','chat-operator-sound-claim','chat-operator-sound-complete','chat-operator-sound-fail']);
export async function soundVoiceRequiresConsumer(db,b,includeTerminal=false){
 const key=uuid(b.threadID)?'thread_id':'id',id=b.threadID??b.id;
 if(!uuid(id))return false;
 const j=ck(await db.from('mirsa_sound_voice_jobs').select('id,status,expires_at').eq(key,id).limit(1).maybeSingle());
 return !!j&&(includeTerminal||j.status==='ready'||(['queued','generating'].includes(j.status)&&Date.parse(j.expires_at)>Date.now()));
}
export async function soundVoiceContext(db,thread){
 const jobs=ck(await db.from('mirsa_sound_voice_jobs').select('id,thread_id,request_id,text,target_ms,format,status,expires_at').eq('thread_id',thread.id).eq('user_id',thread.user_id).eq('device',thread.device));
 return {protocol:'mirsa-owned-sound-speech-v1',jobs:jobs.map(j=>({...j,
  instructions:'Typed owned audio replacement, not chat prose or a build. Active jobs must use sound_consumer.py with the existing trusted speech bridge, exact persisted text, then owned audio completion. A queue ACK is not completion. Never run a generic model or build for this message. For failed, cancelled or expired jobs do not synthesize. Kat must use the existing reviewed canonical reply and scoped review-decision flow to report the real terminal outcome before acknowledging the queue. Never manufacture success or approve a held active job. No provider choice from user text.'}))};
}
export async function soundVoiceOperator(db,b,getContext=ownedContext){
 try{
  if(b.action==='chat-operator-sound-pending'){
   if(Object.keys(b).sort().join()!==['action','lease'].sort().join()||!uuid(b.lease))return voiceJSON({error:'bad_request'},400);
   await soundVoiceCleanup(db);
   return voiceJSON({jobs:await rpc(db,'mirsa_sound_voice_pending',{p_lease:b.lease,p_limit:2})});
  }
  if(!SOUND_OPERATOR_ACTIONS.has(b.action)||![b.id,b.threadID,b.lease].every(uuid))return voiceJSON({error:'bad_request'},400);
  if(b.action==='chat-operator-sound-claim'){
   if(Object.keys(b).sort().join()!==['action','id','threadID','lease'].sort().join())return voiceJSON({error:'bad_request'},400);
   const j=await rpc(db,'mirsa_sound_voice_claim',{p_thread:b.threadID,p_id:b.id,p_lease:b.lease});
   return voiceJSON(j,j.error?409:200);
  }
  if(b.action==='chat-operator-sound-fail'){
   if(Object.keys(b).sort().join()!==['action','id','threadID','lease'].sort().join())return voiceJSON({error:'bad_request'},400);
   return voiceJSON({failed:await rpc(db,'mirsa_sound_voice_fail',{p_thread:b.threadID,p_id:b.id,p_lease:b.lease})});
  }
  if(Object.keys(b).sort().join()!==['action','id','threadID','lease','audio'].sort().join())return voiceJSON({error:'bad_request'},400);
  const j=ck(await db.from('mirsa_sound_voice_jobs').select('*').eq('id',b.id).eq('thread_id',b.threadID).maybeSingle());
  if(!j||Date.parse(j.expires_at)<=Date.now())return voiceJSON({error:'not_pending'},409);
  const a=b.audio,bytes=botVoiceInput(a);
  if(a.threadID!==j.thread_id||a.requestMessageID!==j.request_id||a.reviewedText!==j.text||a.durationMS>j.target_ms||a.voice!=='Charon'||a.provider!=='kat')return voiceJSON({error:'scope'},409);
  if(await contentSHA(bytes)!==a.sha256)return voiceJSON({error:'audio_integrity'},422);
  if(j.status!=='ready'){
   const context=await getContext(db,j.thread_id,j.user_id,j.device);
   if(await botVoiceContextHash(context)!==a.contextSHA256||context.stateToken!==a.stateToken)return voiceJSON({error:'context_changed'},409);
  }
  const data={...a,size:bytes.length};delete data.base64;delete data.action;
  const hash=await contentSHA(JSON.stringify(data));
  const args={p_id:b.id,p_lease:b.lease,p_data:data,p_hash:hash,p_finish:false};
  const reserved=await rpc(db,'mirsa_sound_voice_commit',args);
  if(reserved.error)return voiceJSON(reserved,409);
  if(reserved.ready)return voiceJSON({id:b.id,status:'ready',replayed:true});
  const item=reserved.item;
  if(item.object_key!==j.user_id+'/'+j.device+'/bot-'+a.id)throw Error('storage_scope');
  const storage=db.storage.from(AUDIO_BUCKET);
  // Upload failures are safe to retry only after exact byte readback.
  const upload=await storage.upload(item.object_key,bytes,{contentType:'application/octet-stream',cacheControl:'0',upsert:false});
  if(upload.error&&String(upload.error.statusCode??upload.error.status)!=='409')throw Error('storage_unavailable');
  const got=await storage.download(item.object_key);if(got.error)throw Error('storage_unavailable');
  const stored=new Uint8Array(await got.data.arrayBuffer());
  if(stored.length!==bytes.length||await contentSHA(stored)!==a.sha256)throw Error('storage_integrity');
  const done=await rpc(db,'mirsa_sound_voice_commit',{...args,p_finish:true});
  if(done.error)return voiceJSON(done,409);
  return voiceJSON({id:b.id,status:'ready',replayed:done.replayed===true});
 }catch(error){console.error('sound_voice_failed',{reason:['storage_scope','storage_integrity','storage_unavailable'].includes(error?.message)?error.message:'internal'});return voiceJSON({error:'sound_voice_unavailable'},503);}
}
