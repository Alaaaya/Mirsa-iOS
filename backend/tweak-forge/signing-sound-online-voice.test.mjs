import {test} from 'node:test';
import assert from 'node:assert/strict';
import {webcrypto} from 'node:crypto';
import {voiceInput,signingSoundOnlineVoice} from './signing-sound-online-voice.mjs';
globalThis.crypto ??= webcrypto;
const user='10000000-0000-0000-0000-000000000000',device='20000000-0000-0000-0000-000000000000',id='30000000-0000-0000-0000-000000000000';
const create={action:'sound-voice-create',id,text:'مرحبا',targetDurationMS:60000,format:'caf'};
function fixture(overrides={}) {
 let wakes=0;
 const row={id,user_id:user,device,status:'queued',targetDurationMS:60000,expiresAt:new Date(Date.now()+180000).toISOString()};
 const a={consumerProtocol:'mirsa-owned-sound-speech-v1',authenticate:async()=>({user,device}),reserveOriginal:async()=>({row}),wakeOriginal:async()=>{wakes++;},ownedJob:async()=>row,cancelOwned:async()=>({...row,status:'cancelled'}),ownedAudio:async()=>new Uint8Array(),...overrides};
 return {a,row,route:signingSoundOnlineVoice(a),wakes:()=>wakes};
}
const req=new Request('https://example.invalid');
for (const [name,patch] of Object.entries({empty:{text:' '},long:{text:'x'.repeat(501)},duration:{targetDurationMS:60001},zero:{targetDurationMS:0},format:{format:'mp4'},url:{url:'http://127.0.0.1'},surrogate:{text:'\ud800'},id:{id:'../bad'}})) test(`rejects ${name}`,()=>assert.throws(()=>voiceInput({...create,...patch})));
test('Unicode scalar limit aligns with server and Swift',()=>assert.doesNotThrow(()=>voiceInput({...create,text:'😀'.repeat(500)})));
test('auth required on all actions',async()=>{for(const action of ['sound-voice-create','sound-voice-status','sound-voice-download','sound-voice-cancel']){const f=fixture({authenticate:async()=>null});assert.equal((await f.route(req,action===create.action?create:{action,id})).status,401);assert.equal(f.wakes(),0);}});
test('missing actual consumer wiring refuses before persistence',async()=>{let writes=0;const f=fixture({consumerProtocol:null,reserveOriginal:async()=>{writes++;}});assert.equal((await f.route(req,create)).status,503);assert.equal(writes,0);});
test('existing queue original precedes relay wake',async()=>{const order=[];const f=fixture();f.a.reserveOriginal=async()=>{order.push('persist');return {row:f.row}};f.a.wakeOriginal=async()=>order.push('existing-relay');assert.equal((await f.route(req,create)).status,202);assert.deepEqual(order,['persist','existing-relay']);});
test('atomic adapter quota and idempotency errors do not wake',async()=>{for(const [error,status] of [['rate_limit',429],['conflict',409]]){const f=fixture({reserveOriginal:async()=>({error})});assert.equal((await f.route(req,create)).status,status);assert.equal(f.wakes(),0);}});
test('owner fences create/status/download/cancel',async()=>{for(const field of ['user_id','device','id']){for(const action of ['sound-voice-create','sound-voice-status','sound-voice-download','sound-voice-cancel']){const f=fixture();f.row[field]='40000000-0000-0000-0000-000000000000';assert.equal((await f.route(req,action===create.action?create:{action,id})).status,404);}}});
test('expiry blocks retrieval',async()=>{const f=fixture();f.row.expiresAt='2000-01-01';assert.equal((await f.route(req,{action:'sound-voice-download',id})).status,410);});
test('not ready has no audio fetch',async()=>{const f=fixture({ownedAudio:()=>{throw Error('should not read')}});assert.equal((await f.route(req,{action:'sound-voice-download',id})).status,409);});
test('ready bytes require exact hash, size and owned post-read fence',async()=>{const bytes=new Uint8Array([1,2,3]);const hash=Buffer.from(await crypto.subtle.digest('SHA-256',bytes)).toString('hex');const f=fixture({ownedAudio:async()=>bytes});Object.assign(f.row,{status:'ready',size:3,mime:'audio/mp4',durationMS:1000,sha256:hash});const result=await f.route(req,{action:'sound-voice-download',id});assert.equal(result.status,200);assert.deepEqual(new Uint8Array(await result.arrayBuffer()),bytes);assert.equal(result.headers.get('cache-control'),'private, no-store');f.row.sha256='a'.repeat(64);assert.equal((await f.route(req,{action:'sound-voice-download',id})).status,503);});
test('cancellation during storage read prevents delivery',async()=>{const bytes=new Uint8Array([1]);const f=fixture();Object.assign(f.row,{status:'ready',size:1,mime:'audio/mp4',durationMS:1,sha256:Buffer.from(await crypto.subtle.digest('SHA-256',bytes)).toString('hex')});f.a.ownedAudio=async()=>{f.row.status='cancelled';return bytes};assert.equal((await f.route(req,{action:'sound-voice-download',id})).status,404);});
test('internal exceptions do not expose text or tokens',async()=>{const f=fixture({authenticate:async()=>{throw Error('secret private text')}});const r=await f.route(req,create);assert.equal(r.status,503);assert.equal((await r.text()).includes('secret'),false);});
test('unrelated route untouched',async()=>assert.equal(await fixture().route(req,{action:'gallery'}),null));
