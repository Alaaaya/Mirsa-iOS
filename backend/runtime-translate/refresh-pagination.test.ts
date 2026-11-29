import {createHandler} from './index.ts';
const vector=JSON.parse(await Deno.readTextFile(new URL('../../runtime-translation/fixtures/ActivationPublicVector.json',import.meta.url)));
function assert(v:unknown,m='refresh pagination assertion'){if(!v)throw Error(m);}
const enc=new TextEncoder();
// In-memory store: labels persist through queue, gain a translation through
// store, then surface through refresh_page and lookup — the same order the
// handler relies on in production.
function mockDb(){
 const labels=new Map<string,{translation?:string}>();
 const rpc=async(name:string,args:any)=>{
  if(name==='mirsa_runtime_reserve')return{data:true};
  if(name==='mirsa_runtime_queue'){for(const it of args.p_items)if(!labels.has(it.text))labels.set(it.text,{});return{data:1};}
  if(name==='mirsa_runtime_receipt')return{data:args.p_items.map((it:any)=>({source:it.text,labelId:'11111111-1111-4111-8111-111111111111',reviewId:'22222222-2222-4222-8222-222222222222',kind:'missing',version:1}))};
  if(name==='mirsa_runtime_lookup')return{data:[...labels.entries()].filter(([source,v])=>v.translation && (args.p_sources as string[]).includes(source)).map(([source,v])=>({source,translation:v.translation,version:1,provenance:'gemini'}))};
  if(name==='mirsa_runtime_refresh_page'){
    const all=[...labels.entries()].filter(([,v])=>v.translation).map(([source,v],i)=>({id:'11111111-1111-4111-8111-'+String(i).padStart(12,'0'),source,translation:v.translation as string,version:1,provenance:'gemini'}));
    const limit=Math.min(Math.max(Number(args.p_limit ?? 5000),1),10000);
    const start=typeof args.p_after==='string' ? all.findIndex(r=>r.id===args.p_after)+1 : 0;
    let bytes=0;const entries=[];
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
 return {rpc,auth:{getUser:async()=>({data:{user:{id:'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'}},error:null})},labels};
}
const env=(k:string)=>({RUNTIME_PUBLIC_ENDPOINT:'https://fixture.invalid/runtime',SUPABASE_URL:'https://fixture.invalid',SUPABASE_SERVICE_ROLE_KEY:'fixture',
 RUNTIME_LLM_MODEL:'gemini-2.5-flash',RUNTIME_LLM_API_KEY:'fixture-key',
 RUNTIME_LLM_BASE_URL:'https://generativelanguage.googleapis.com/v1beta/openai',
 RUNTIME_STRONG_MODELS:'gemini-2.5-flash',RUNTIME_PROVIDER_ORIGINS:'https://generativelanguage.googleapis.com'} as Record<string,string>)[k];
// Provider stub: translates every requested id to the same Arabic string,
// reading the ids from the request body like the real provider would.
function installProviderStub(){
 const originalFetch=globalThis.fetch;
 globalThis.fetch=async(input:RequestInfo|URL,init?:RequestInit):Promise<Response>=>{
  const url=typeof input==='string'?new URL(input):input instanceof URL?input:new URL(input.url);
  if(url.origin==='https://generativelanguage.googleapis.com'&&url.pathname==='/v1beta/openai/chat/completions'){
   const body=JSON.parse(typeof init?.body==='string'?init.body:'{}');
   const items=JSON.parse(body.messages?.[1]?.content ?? '{}') as Record<string,string>;
   const map=Object.fromEntries(Object.keys(items).map(id=>[id,'ترجمة عربية']));
   return Response.json({model:'gemini-2.5-flash',choices:[{message:{content:JSON.stringify(map)}}]});
  }
  return await originalFetch(input,init);
 };
 return ()=>{globalThis.fetch=originalFetch;};
}
Deno.test('missing path (dylib flush batch): 16 texts queue durably, translate, and return through the paged refresh; a repeat reports stored translations without a provider call', async () => {
 const oldNow = Date.now; Date.now = () => 2000000010*1000;
 const restore = installProviderStub();
 // Count provider calls on top of the stub: a repeat report must serve
 // stored translations and spend no provider call.
 let providerCalls = 0;
 const stubbed = globalThis.fetch;
 globalThis.fetch = async (input: RequestInfo|URL, init?: RequestInit): Promise<Response> => {
  const url = typeof input === 'string' ? new URL(input) : input instanceof URL ? input : new URL(input.url);
  if (url.origin === 'https://generativelanguage.googleapis.com' && url.pathname === '/v1beta/openai/chat/completions') providerCalls++;
  return await stubbed(input, init);
 };
 try {
  const db = mockDb();
  const handler = createHandler(env, () => db);
  // One dylib flush batch: 16 untranslated texts reported from inside the app.
  const items = Array.from({length: 16}, (_, i) => ({id: 'm' + i, text: 'Missing label ' + i + ' shown on first launch'}));
  const post = (action: string) => handler(new Request('https://fixture.invalid/runtime', {method: 'POST', headers: {'content-type': 'application/json', authorization: 'Bearer ' + vector.token, 'x-mirsa-activation': vector.activation}, body: JSON.stringify({action, bundleId: vector.bundleId, revision: vector.revision, consent: true, items})}));
  const first = await post('missing');
  const firstBody = await first.json();
  assert(first.status === 200, JSON.stringify(firstBody).slice(0, 200));
  assert(Object.keys(firstBody.translations).length === 16, 'first missing returned ' + Object.keys(firstBody.translations).length + ' of 16');
  assert(firstBody.queue?.persisted === true && firstBody.queue.entries.length === 16, 'no durable queue receipt for the batch');
  assert(db.labels.size === 16, 'queued labels: ' + db.labels.size);
  assert(providerCalls === 1, 'first missing must spend exactly one provider call, spent ' + providerCalls);
  // The paged refresh returns all 16 in one page.
  const refresh = await handler(new Request('https://fixture.invalid/runtime', {method: 'POST', headers: {'content-type': 'application/json', authorization: 'Bearer ' + vector.token, 'x-mirsa-activation': vector.activation}, body: JSON.stringify({action: 'refresh', bundleId: vector.bundleId, revision: vector.revision, consent: true, limit: 5000})}));
  const refreshBody = await refresh.json();
  assert(refresh.status === 200, JSON.stringify(refreshBody).slice(0, 200));
  assert(refreshBody.entries.length === 16, 'refresh returned ' + refreshBody.entries.length + ' of 16');
  assert(refreshBody.nextCursor === null);
  // A repeat report serves stored translations without a provider call.
  const second = await post('missing');
  const secondBody = await second.json();
  assert(second.status === 200, JSON.stringify(secondBody).slice(0, 200));
  assert(Object.keys(secondBody.translations).length === 16);
  assert(providerCalls === 1, 'repeat missing must not call the provider again, calls: ' + providerCalls);
 } finally { Date.now = oldNow; restore(); }
});

Deno.test('50k-text signing: every text queues and every translation returns through the paged refresh',async()=>{
 const oldNow=Date.now;Date.now=()=>2000000010*1000;
 const restore=installProviderStub();
 try{
  const db=mockDb();
  const handler=createHandler(env,()=>db);
  // 50,000 distinct UI texts in 128-item groups, exactly as the signer sends them.
  const total=50000, groupSize=128;
  const sources=Array.from({length:total},(_,i)=>'Menu item '+String(i).padStart(5,'0')+' with more public interface context before confirming selection');
  for(let start=0;start<total;start+=groupSize){
    const items=sources.slice(start,start+groupSize).map((text,i)=>({id:'s'+(start+i),text}));
    const response=await handler(new Request('https://fixture.invalid/runtime',{method:'POST',headers:{'content-type':'application/json',authorization:'Bearer fixture-user-token-1234567890','x-mirsa-activation':vector.activation},body:JSON.stringify({action:'dictionary',bundleId:vector.bundleId,revision:vector.revision,consent:true,items})}));
    const body=await response.json();
    assert(response.status===200,JSON.stringify(body).slice(0,200));
    assert(Object.keys(body.translations).length===items.length,'batch '+start+' returned '+Object.keys(body.translations).length+' of '+items.length);
  }
  assert(db.labels.size===total,'queued labels: '+db.labels.size);
  // Page the refresh until nextCursor is null: every text exactly once.
  const seen=new Set<string>();let cursor:string|null=null,pages=0;
  for(;;){
    const response=await handler(new Request('https://fixture.invalid/runtime',{method:'POST',headers:{'content-type':'application/json',authorization:'Bearer '+vector.token,'x-mirsa-activation':vector.activation},body:JSON.stringify({action:'refresh',bundleId:vector.bundleId,revision:vector.revision,consent:true,...(cursor?{cursor}:{}),limit:5000})}));
    const raw=await response.text();
    assert(response.status===200,raw.slice(0,200));
    assert(enc.encode(raw).length<8*1024*1024,'page exceeds the 8MiB transport cap');
    const parsed=JSON.parse(raw);assert(parsed.total===total);
    for(const e of parsed.entries){assert(!seen.has(e.source),'duplicate source in refresh');seen.add(e.source);assert(e.translation==='ترجمة عربية');}
    pages++;
    if(!parsed.nextCursor)break;cursor=parsed.nextCursor;
    assert(pages<1000,'paging loop did not terminate');
  }
  assert(pages===10,'pages: '+pages);
  assert(seen.size===total,'refreshed entries: '+seen.size);
 }finally{Date.now=oldNow;restore();}
});
