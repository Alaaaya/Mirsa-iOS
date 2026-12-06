// Integration fixture: real adapters + canonical PostgreSQL lifecycle.
// Supabase wire transport and private blob store are isolated local substitutes.
import {soundVoiceApp,soundVoiceOperator,soundVoiceContext,soundVoiceCleanup} from './sound-voice-adapters.mjs';
import {chatOperator,recoveryTurn} from './chat.mjs';
import {contentSHA} from './fix-inbox.mjs';
import {botVoiceContextHash} from './bot-voice.mjs';
const assert=(v,m)=>{if(!v)throw Error(m??'assertion');};
const quote=x=>"'"+String(x).replaceAll("'","''")+"'";
async function sql(query){
 const p=new Deno.Command('/usr/bin/psql',{args:['-d','postgres','-At','-v','ON_ERROR_STOP=1','-c',query],stdout:'piped',stderr:'piped'});
 const r=await p.output();if(!r.success)throw Error(new TextDecoder().decode(r.stderr));
 return new TextDecoder().decode(r.stdout).trim();
}
const result=async query=>({data:JSON.parse(await sql(query)||'null'),error:null});
const ident=x=>{if(!/^[a-z_]+$/.test(x))throw Error('fixture_identifier');return x;};
class Query{
 constructor(table){this.table=ident(table);this.where=[];this.columns='*';}
 update(values){this.values=values;return this;}
 select(cols){this.columns=cols.split(',').map(x=>x==='*'?'*':ident(x)).join(',');return this;}
 eq(k,v){this.where.push(ident(k)+'='+quote(v));return this;}
 gt(k,v){this.where.push(ident(k)+'>'+quote(v));return this;}
 maybeSingle(){return this.exec(true);}
 then(a,b){return this.exec(false).then(a,b);}
 async exec(single){
  if(this.values){await sql('update '+this.table+' set '+Object.entries(this.values).map(([k,v])=>ident(k)+'='+quote(v)).join(',')+' where '+this.where.join(' and '));return {data:null,error:null};}
  const inner='select '+this.columns+' from '+this.table+(this.where.length?' where '+this.where.join(' and '):'');
  return result('select '+(single?'(select to_jsonb(x) from ('+inner+') x)':'coalesce((select jsonb_agg(x) from ('+inner+") x),'[]'::jsonb)"));
 }
}
const blobs=new Map();let storageReadHook=null;
const db={
 from:t=>new Query(t),
 rpc:(name,args)=>name==='mirsa_sound_voice_cleanup_candidates'?result("select coalesce(jsonb_agg(x),'[]'::jsonb) from mirsa_sound_voice_cleanup_candidates() x"):result('select '+ident(name)+'('+Object.entries(args).map(([k,v])=>ident(k)+'=>'+(typeof v==='boolean'?String(v):typeof v==='object'?quote(JSON.stringify(v))+'::jsonb':quote(v))).join(',')+')'),
 storage:{from:()=>({
  remove:async keys=>{for(const k of keys)blobs.delete(k);return {error:null};},
  upload:async(k,b)=>{if(blobs.has(k))return {error:'exists'};blobs.set(k,new Uint8Array(b));return {error:null};},
  download:async k=>{if(storageReadHook)await storageReadHook();return blobs.has(k)?{data:new Blob([blobs.get(k)]),error:null}:{error:'missing'};}
 })}
};
const uid=()=>crypto.randomUUID();
const user=uid(),device=uid(),token='d'.repeat(64),id=uid(),lease=uid();
await sql("alter table mirsa_forge_fix_devices add column if not exists token_hash text");
await sql('insert into auth.users values('+quote(user)+');insert into mirsa_forge_fix_devices values('+quote(user)+','+quote(device)+','+quote(await contentSHA(token))+');insert into mirsa_forge_devices values('+quote(user)+','+quote(device)+')');
const req=(t=token,d=device)=>new Request('https://fixture.invalid',{headers:{'x-mirsa-device':d,'x-mirsa-device-token':t}});
const app=(action,extra={})=>soundVoiceApp(req(),db,user,{action,id,...extra});
assert((await soundVoiceApp(req('x'),db,user,{action:'sound-voice-status',id})).status===401,'device auth must be canonical');
let r=await app('sound-voice-create',{text:'مرحبا',targetDurationMS:60000,format:'caf'});assert(r.status===202);
const j=JSON.parse(await sql('select to_jsonb(x) from mirsa_sound_voice_jobs x where id='+quote(id)));
r=await soundVoiceOperator(db,{action:'chat-operator-sound-claim',id,threadID:j.thread_id,lease});assert(r.status===200);
assert((await chatOperator(db,{action:'chat-operator-reply',threadID:j.thread_id,id:uid(),text:'not allowed',done:true})).status===409,'typed active jobs cannot become generic text');
assert((await recoveryTurn(db,null,()=>{throw Error('must not generate chat');},{id,thread_id:j.thread_id,user_id:user,device},{})).error==='held','recovery holds typed jobs');
assert((await soundVoiceContext(db,{id:j.thread_id,user_id:user,device})).jobs[0].id===id,'existing operator typed read');
const snapshot={stateToken:'fixture-state',messages:[{id,role:'user',text:j.text}]};
const raw=await Deno.readFile(Deno.env.get('SOUND_AUDIO_FIXTURE'));
const audio={action:'chat-operator-send-audio',id:uid(),threadID:j.thread_id,requestMessageID:id,requestedByUser:true,
 requestEvidence:'Typed owned sound replacement request '+id,reviewedText:j.text,contextSHA256:await botVoiceContextHash(snapshot),stateToken:snapshot.stateToken,
 voice:'Charon',provider:'gemini',durationMS:1000,sha256:await contentSHA(raw),base64:btoa(String.fromCharCode(...raw))};
const complete={action:'chat-operator-sound-complete',id,threadID:j.thread_id,lease,audio};
r=await soundVoiceOperator(db,complete,async()=>snapshot);assert(r.status===200,JSON.stringify(await r.clone().json()));
const info=await (await app('sound-voice-status')).json();assert(info.status==='ready'&&info.sha256===audio.sha256&&info.size===raw.length);
r=await app('sound-voice-download');assert(r.status===200&&await contentSHA(new Uint8Array(await r.arrayBuffer()))===audio.sha256,'owned bytes');
assert((await soundVoiceApp(req(token,uid()),db,user,{action:'sound-voice-download',id})).status===401,'different device');
const other=uid();await sql('insert into auth.users values('+quote(other)+');insert into mirsa_forge_fix_devices values('+quote(other)+','+quote(device)+','+quote(await contentSHA(token))+');insert into mirsa_forge_devices values('+quote(other)+','+quote(device)+')');
assert((await soundVoiceApp(req(),db,other,{action:'sound-voice-download',id})).status===404,'different owner');
r=await soundVoiceOperator(db,complete,async()=>{throw Error('ready replay must not re-review');});assert(r.status===200,'ready idempotency');
storageReadHook=async()=>{storageReadHook=null;await app('sound-voice-cancel');};
r=await app('sound-voice-download');assert(r.status!==200,'cancel during storage read must not deliver');
await sql("update mirsa_sound_voice_jobs set expires_at=clock_timestamp()-interval '1 second' where id="+quote(id));
assert((await app('sound-voice-download')).status===410,'expiry denies owned result retrieval');
assert(await soundVoiceCleanup(db)===0,'unexpired canonical speech retained');
await sql("update mirsa_bot_voice_replies set expires_at=clock_timestamp()-interval '1 second' where request_id="+quote(id));
await sql("update mirsa_chat_messages m set result=jsonb_set(m.result,'{voice,expiresAt}',to_jsonb(a.expires_at)) from mirsa_bot_voice_replies a where a.message_id=m.id and a.request_id="+quote(id));
const projectionSQL="select jsonb_array_length(mirsa_bot_voice_answer_projection("+quote(j.thread_id)+","+quote(user)+","+quote(device)+")->'answers')";
assert(await sql(projectionSQL)==='1','expired playback still has trusted answer evidence');
assert(await soundVoiceCleanup(db)===1&&blobs.size===0,'expired owned audio physically purged through native cleanup');
assert(await soundVoiceCleanup(db)===0,'bounded cleanup idempotency');
assert(await sql(projectionSQL)==='1','physical purge preserves trusted historical projection');
assert(await sql("select status from mirsa_bot_voice_replies where request_id="+quote(id))==='ready','historical answer evidence retained');
console.log('PASS real adapter/canonical device auth, SQL lifecycle, typed operator consumer completion, private result retrieval, owner fences, cancellation race (isolated blob/transport)');
