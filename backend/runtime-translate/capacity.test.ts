import {createHandler} from './index.ts';
const vector=JSON.parse(await Deno.readTextFile(new URL('../../runtime-translation/fixtures/ActivationPublicVector.json',import.meta.url)));
function assert(v:unknown,m='capacity assertion'){if(!v)throw Error(m);}
const enc=new TextEncoder();
// Faithful mock of mirsa_runtime_refresh_page: pages by id cursor, at most
// p_limit rows AND ~6MiB of source+translation bytes per page (the real RPC
// byte-bounds pages so no page can trip the 8MiB transport cap), at least
// one row per page so paging always makes progress.
function pageMock(rows:{id:string,source:string,translation:string,version:number,provenance:string}[]) {
  return async (name:string,args:Record<string,unknown>) => {
    if(name==='mirsa_runtime_reserve') return {data:true};
    if(name!=='mirsa_runtime_refresh_page') return {data:rows};
    const limit=Math.min(Math.max(Number(args.p_limit ?? 5000),1),10000);
    const after=typeof args.p_after==='string' ? args.p_after : null;
    const start=after===null ? 0 : rows.findIndex(r=>r.id===after)+1;
    let bytes=0,last:string|null=null; const entries=[];
    for(let i=start;i<rows.length && entries.length<limit;i++){
      const size=enc.encode(rows[i].source).length+enc.encode(rows[i].translation).length;
      if(entries.length>0 && bytes+size>6*1024*1024) break;
      bytes+=size; last=rows[i].id;
      // The real RPC returns entries without the id (the cursor is not an entry field).
      entries.push({source:rows[i].source,translation:rows[i].translation,version:rows[i].version,provenance:rows[i].provenance});
    }
    const more=last!==null && rows.findIndex(r=>r.id===last)+1<rows.length;
    return {data:{entries,next:more?last:null,total:rows.length}};
  };
}
function uuid(i:number){return '11111111-1111-4111-8111-'+String(i).padStart(12,'0');}
function makeEntries(n:number){return Array.from({length:n},(_,i)=>({id:uuid(i),source:'Menu item '+i.toString(16).padStart(4,'0').replace(/[0-9a-f]/g,c=>'abcdefghijklmnop'[parseInt(c,16)]),translation:'خيار من قائمة التطبيق لعرض تفاصيل العنصر المحدد',version:2,provenance:'kat'}));}
Deno.test('paginated refresh returns the full dictionary: 10k, 20k+ and long texts',async()=>{
 const oldNow=Date.now;Date.now=()=>2000000010*1000;
 try{
  const entries=makeEntries(10000);
  // One long source (>256 chars): the removed length ceiling must not
  // reject it anywhere on the refresh path.
  entries[0]={...entries[0],source:'Menu item '+'L'.repeat(300)};
  let rows=entries;
  const handler=createHandler(k=>({RUNTIME_STAGING_ONLY:'true',RUNTIME_STAGING_KAT_ONLY:'true',RUNTIME_PUBLIC_ENDPOINT:'https://fixture.invalid/runtime',SUPABASE_URL:'https://fixture.invalid',SUPABASE_SERVICE_ROLE_KEY:'fixture'} as Record<string,string>)[k],()=>({rpc:pageMock(rows)}));
  const req=(cursor?:string|null,limit?:number)=>new Request('https://fixture.invalid/runtime',{method:'POST',headers:{'content-type':'application/json',authorization:'Bearer '+vector.token,'x-mirsa-activation':vector.activation},body:JSON.stringify({action:'refresh',bundleId:vector.bundleId,revision:vector.revision,consent:true,...(cursor?{cursor}:{}),...(limit?{limit}:{})})});
  async function pageAll(limit=5000){
    const seen:{source:string,translation:string}[]=[];let cursor:string|null=null,pages=0;
    for(;;){
      const response=await handler(req(cursor,limit));const raw=await response.text();
      assert(response.status===200,raw);assert(enc.encode(raw).length<8*1024*1024,'page exceeds the 8MiB transport cap');
      const parsed=JSON.parse(raw);assert(parsed.total===rows.length);
      seen.push(...parsed.entries);pages++;
      if(!parsed.nextCursor)break;cursor=parsed.nextCursor;
      assert(pages<1000,'paging loop did not terminate');
    }
    return {seen,pages};
  }
  let out=await pageAll(5000);
  assert(out.pages===2);assert(out.seen.length===10000);
  assert(JSON.stringify(out.seen)===JSON.stringify(entries.map(({id,...rest})=>rest)));
  // The old 20k cap is gone: 20,001 rows page through with no 503.
  rows=makeEntries(20001);out=await pageAll(5000);
  assert(out.pages===5);assert(out.seen.length===20001);
  // Long translations (1024 chars each) page through too: the byte bound
  // splits them into smaller pages instead of failing the whole refresh.
  rows=entries.map(x=>({...x,translation:'ش'.repeat(1024)}));out=await pageAll(5000);
  assert(out.seen.length===10000);assert(out.pages>2);
 }finally{Date.now=oldNow;}
});
