import {createHandler} from './index.ts';
const vector=JSON.parse(await Deno.readTextFile(new URL('../../runtime-translation/fixtures/ActivationPublicVector.json',import.meta.url)));
function assert(v:unknown,m='dictionary provider-empty assertion'){if(!v)throw Error(m);}
// Stateful mock store: labels persist through queue, then gain a translation
// through store, then surface through refresh — the same order the handler
// relies on in production.
function mockDb(seed: Record<string,string> = {}){
 const labels=new Map<string,{translation?:string}>(Object.entries(seed).map(([source,translation])=>[source,{translation}]));
 const rpc=async(name:string,args:any)=>{
  if(name==='mirsa_runtime_reserve')return{data:true};
  if(name==='mirsa_runtime_queue'){for(const it of args.p_items)if(!labels.has(it.text))labels.set(it.text,{});return{data:1};}
  if(name==='mirsa_runtime_receipt')return{data:args.p_items.map((it:any)=>({source:it.text,labelId:'11111111-1111-4111-8111-111111111111',reviewId:'22222222-2222-4222-8222-222222222222',kind:'missing',version:1}))};
  if(name==='mirsa_runtime_refresh')return{data:[...labels.entries()].filter(([,v])=>v.translation).map(([source,v])=>({source,translation:v.translation,version:1,provenance:'gemini'}))};
  // The dictionary flow looks up exactly the batch's sources (not the whole
  // dictionary) before and after the provider call.
  if(name==='mirsa_runtime_lookup')return{data:[...labels.entries()].filter(([source,v])=>v.translation && (args.p_sources as string[]).includes(source)).map(([source,v])=>({source,translation:v.translation,version:1,provenance:'gemini'}))};
  // Paged refresh: rows in insertion order, at most p_limit rows AND ~6MiB
  // of bytes per page (the real RPC's byte bound), at least one row.
  if(name==='mirsa_runtime_refresh_page'){
    const all=[...labels.entries()].filter(([,v])=>v.translation).map(([source,v],i)=>({id:'11111111-1111-4111-8111-'+String(i).padStart(12,'0'),source,translation:v.translation as string,version:1,provenance:'gemini'}));
    const limit=Math.min(Math.max(Number(args.p_limit ?? 5000),1),10000);
    const start=typeof args.p_after==='string' ? all.findIndex(r=>r.id===args.p_after)+1 : 0;
    const enc=new TextEncoder();let bytes=0;const entries=[];
    for(let i=start;i<all.length && entries.length<limit;i++){
      const size=enc.encode(all[i].source).length+enc.encode(all[i].translation).length;
      if(entries.length>0 && bytes+size>6*1024*1024) break;
      bytes+=size;entries.push({source:all[i].source,translation:all[i].translation,version:1,provenance:'gemini'});
    }
    const last=entries.length>0 ? all[start+entries.length-1].id : null;
    const more=last!==null && all.findIndex(r=>r.id===last)+1<all.length;
    return{data:{entries,next:more?last:null,total:all.length}};
  }
  if(name==='mirsa_runtime_provider_slot')return{data:true};
  if(name==='mirsa_runtime_provider_backoff')return{data:true};
  if(name==='mirsa_runtime_store'){for(const e of args.p_entries){const l=labels.get(e.source);if(l)l.translation=e.translation;}return{data:args.p_entries.length};}
  return{data:null};
 };
 return {rpc,auth:{getUser:async()=>({data:{user:{id:'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'}},error:null})}};
}
const env=(k:string)=>({RUNTIME_PUBLIC_ENDPOINT:'https://fixture.invalid/runtime',SUPABASE_URL:'https://fixture.invalid',SUPABASE_SERVICE_ROLE_KEY:'fixture',
 RUNTIME_LLM_MODEL:'gemini-2.5-flash',RUNTIME_LLM_API_KEY:'fixture-key',
 RUNTIME_LLM_BASE_URL:'https://generativelanguage.googleapis.com/v1beta/openai',
 RUNTIME_STRONG_MODELS:'gemini-2.5-flash',RUNTIME_PROVIDER_ORIGINS:'https://generativelanguage.googleapis.com'} as Record<string,string>)[k];
const req=()=>new Request('https://fixture.invalid/runtime',{method:'POST',headers:{'content-type':'application/json',authorization:'Bearer fixture-user-token-1234567890','x-mirsa-activation':vector.activation},body:JSON.stringify({action:'dictionary',bundleId:vector.bundleId,revision:vector.revision,consent:true,items:[{id:'a',text:'Welcome back'}]})});
// Scripted provider: each entry is an HTTP status (503/429) or the JSON map
// the provider returns. Every call is counted so tests can prove a retry
// happened — or that a stored translation needed no provider call at all.
let providerCalls = 0;
let providerScript: Array<number | Record<string,string> | "network"> = [];
let providerOut: Record<string,string> = {};
function installProviderStub(){
 const originalFetch=globalThis.fetch;
 globalThis.fetch=async(input:RequestInfo|URL,init?:RequestInit):Promise<Response>=>{
  const url=typeof input==='string'?new URL(input):input instanceof URL?input:new URL(input.url);
  if(url.origin==='https://generativelanguage.googleapis.com'&&url.pathname==='/v1beta/openai/chat/completions'){
   providerCalls++;
   const next=providerScript.shift();
   if(next==='network') throw new TypeError('synthetic provider transport failure');
   if(typeof next==='number') return new Response(null,{status:next});
   return Response.json({model:'gemini-2.5-flash',choices:[{message:{content:JSON.stringify(next ?? providerOut)}}]});
  }
  return await originalFetch(input,init);
 };
 return ()=>{globalThis.fetch=originalFetch;};
}
Deno.test('dictionary with zero usable provider translations defers as provider_empty with queue receipts',async()=>{
 const oldNow=Date.now;Date.now=()=>2000000010*1000;
 const restore=installProviderStub();
 try{
  providerCalls=0; providerScript=[]; providerOut={a:'Welcome back'}; // echo: no Arabic, filtered out by filterTranslations
  const handler=createHandler(env,()=>mockDb());
  const response=await handler(req());
  const body=await response.json();
  assert(response.status===200,JSON.stringify(body));
  assert(body.deferred==='provider_empty',JSON.stringify(body));
  assert(body.queue?.persisted===true,JSON.stringify(body));
  assert(JSON.stringify(body.translations)==='{}',JSON.stringify(body));
 }finally{Date.now=oldNow;restore();}
});
Deno.test('dictionary with real Arabic provider translations fills the table',async()=>{
 const oldNow=Date.now;Date.now=()=>2000000010*1000;
 const restore=installProviderStub();
 try{
  providerCalls=0; providerScript=[]; providerOut={a:'أهلاً بعودتك'};
  const handler=createHandler(env,()=>mockDb());
  const response=await handler(req());
  const body=await response.json();
  assert(response.status===200,JSON.stringify(body));
  assert(body.deferred===undefined,JSON.stringify(body));
  assert(JSON.stringify(body.translations)===JSON.stringify({a:'أهلاً بعودتك'}),JSON.stringify(body));
 }finally{Date.now=oldNow;restore();}
});
Deno.test('dictionary retries a transient provider 503 with delay and then fills the table',async()=>{
 const oldNow=Date.now;Date.now=()=>2000000010*1000;
 const restore=installProviderStub();
 try{
  providerCalls=0; providerScript=[503,503,{a:'أهلاً بعودتك'}];
  const handler=createHandler(env,()=>mockDb());
  const response=await handler(req());
  const body=await response.json();
  assert(response.status===200,JSON.stringify(body));
  assert(body.deferred===undefined,JSON.stringify(body));
  assert(JSON.stringify(body.translations)===JSON.stringify({a:'أهلاً بعودتك'}),JSON.stringify(body));
  assert(providerCalls===3,'provider calls: '+providerCalls);
 }finally{Date.now=oldNow;restore();}
});
Deno.test('dictionary with three provider 503s defers as provider_503 with queue receipts',async()=>{
 const oldNow=Date.now;Date.now=()=>2000000010*1000;
 const restore=installProviderStub();
 try{
  providerCalls=0; providerScript=[503,503,503];
  const handler=createHandler(env,()=>mockDb());
  const response=await handler(req());
  const body=await response.json();
  assert(response.status===200,JSON.stringify(body));
  assert(body.deferred==='provider_503',JSON.stringify(body));
  assert(body.queue?.persisted===true,JSON.stringify(body));
  assert(JSON.stringify(body.translations)==='{}',JSON.stringify(body));
  assert(providerCalls===3,'provider calls: '+providerCalls);
 }finally{Date.now=oldNow;restore();}
});
Deno.test('dictionary serves an already stored translation without calling the provider',async()=>{
 const oldNow=Date.now;Date.now=()=>2000000010*1000;
 const restore=installProviderStub();
 try{
  providerCalls=0; providerScript=[];
  const handler=createHandler(env,()=>mockDb({'Welcome back':'أهلاً بعودتك'}));
  const response=await handler(req());
  const body=await response.json();
  assert(response.status===200,JSON.stringify(body));
  assert(body.deferred===undefined,JSON.stringify(body));
  assert(JSON.stringify(body.translations)===JSON.stringify({a:'أهلاً بعودتك'}),JSON.stringify(body));
  assert(providerCalls===0,'provider calls: '+providerCalls);
 }finally{Date.now=oldNow;restore();}
});

Deno.test('dictionary retries transport failures then returns durable provider_503 fallback',async()=>{
 const oldNow=Date.now;Date.now=()=>2000000010*1000;
 const restore=installProviderStub();
 try{
  providerCalls=0;providerScript=['network','network','network'];
  const handler=createHandler(env,()=>mockDb());
  const response=await handler(req());
  const body=await response.json();
  assert(response.status===200,JSON.stringify(body));
  assert(body.deferred==='provider_503',JSON.stringify(body));
  assert(body.queue?.persisted===true && body.queue.entries.length===1,JSON.stringify(body));
  assert(JSON.stringify(body.translations)==='{}',JSON.stringify(body));
  assert(providerCalls===3,'provider calls: '+providerCalls);
 }finally{Date.now=oldNow;restore();}
});
