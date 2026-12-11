// Private local operator only. No privileged HTTP route and no key in signed apps.
import {translationRejection,unsafeTextReason} from './logic.mjs';
import {translationEventMetadata} from './translation-event.mjs';
if(Deno.env.get('RUNTIME_STAGING_ONLY')!=='true') throw Error('branch staging opt-in required');
const socket=Deno.env.get('RUNTIME_STAGING_PG_SOCKET')||'',port=Deno.env.get('RUNTIME_STAGING_PG_PORT')||'';
if(!socket.startsWith('/home/kit/')||socket.includes('..')||!/^\d{4,5}$/.test(port))throw Error('local database required');
async function query(sql:string,vars:Record<string,string>={}) {
 const args=['-XAtq','-h',socket,'-p',port,'-d','postgres','-v','ON_ERROR_STOP=1'];
 for(const [k,v] of Object.entries(vars))args.push('-v',k+'='+v);
 const p=new Deno.Command('/usr/bin/psql',{args,stdin:'piped',stdout:'piped',stderr:'piped',signal:AbortSignal.timeout(5000)}).spawn();
 const w=p.stdin.getWriter();await w.write(new TextEncoder().encode(sql));await w.close();
 const r=await p.output();
 if(!r.success){
  // Surface the database reason (e.g. review_conflict_or_invalid from the
  // version compare-and-swap) instead of a bare failure. Only the first
  // ERROR line is used, never DETAIL, so no row values leak out.
  const err=new TextDecoder().decode(r.stderr);
  const m=/ERROR:\s*([^\n]{1,200})/.exec(err);
  throw Error(m?`database operation failed or review conflict: ${m[1]}`:'database operation failed or review conflict');
 }
 return new TextDecoder().decode(r.stdout).trim();
}
const uuid=/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
// Resolve one entry through the given review function ('mirsa_runtime_review'
// for Kat, provenance kat; 'mirsa_runtime_review_muse' for Muse, provenance
// muse). The id is a pending review UUID (the queue path) or a label UUID
// (the final review of an already-translated label, which has no pending
// row). The label version compare-and-swap inside the review function is
// what keeps Muse and Kat from writing over each other: the second writer
// gets review_conflict_or_invalid and must re-read the version.
async function resolveEntry(id:string, expected:string|number, value:string, reviewFn:string, prov:string) {
 if(!uuid.test(id||'')) throw Error(`expected a review or label UUID, got '${id}'`);
 if(!/^\d{1,15}$/.test(String(expected ?? ''))) throw Error(`expected a numeric version, got '${expected}'`);
 const unsafe=unsafeTextReason(value);
 if(unsafe) throw Error(`unsafe translation: ${unsafe}`);
 // A pending review row first; otherwise a label.
 const rowJson=await query("select row_to_json(t) from (select l.id as label_id, l.bundle_id as bundle, l.source, l.translation, l.version, l.provenance from public.mirsa_runtime_labels l join public.mirsa_runtime_reviews r on r.label_id=l.id where r.id=:'id'::uuid and r.status='pending') t;",{id});
 let target:{kind:string,label_id:string,bundle:string,source:string,translation:string|null,version:number,provenance:string|null};
 if(rowJson){ const r=JSON.parse(rowJson); target={kind:'review',...r}; }
 else {
  const labelJson=await query("select row_to_json(t) from (select id as label_id, bundle_id as bundle, source, translation, version, provenance from public.mirsa_runtime_labels where id=:'id'::uuid) t;",{id});
  if(!labelJson) throw Error(`no pending review or label with id '${id}'`);
  const l=JSON.parse(labelJson); target={kind:'label',...l};
 }
 const source=target.source;
 // keep-original (ALAA 2026-11-29): a fragment with no translatable words
 // (symbols, bare codes, format-only strings) is resolved by submitting
 // the source unchanged; it renders identically and drains the queue.
 // Anything else must pass the full diagnostic below.
 const keep=value===source;
 if(!keep){
  const reason=translationRejection(source,value);
  if(reason) throw Error(`rejected translation for '${source}': ${reason}`);
 }
 const clean=keep?value:value.trim();
 if(target.kind==='review'){
  const out=await query(`select public.${reviewFn}(:'id'::uuid,:'expected'::bigint,:'value');`,{id,expected:String(expected),value:clean});
  return JSON.parse(out);
 }
 return await resolveLabel(target,clean,expected,reviewFn,prov);
}
// Correct an already-translated label: open a new pending 'review' row for
// it (candidate = the new translation) and resolve it through the review
// function with the sent expected version (CAS). Afterwards unify the other
// labels with the same (bundle, source) on the corrected translation — the
// sticky correction, same idea as the backfill unify — and drop their
// now-stale pending reviews.
async function resolveLabel(target:{label_id:string,bundle:string,source:string,translation:string|null,version:number,provenance:string|null}, clean:string, expected:string|number, reviewFn:string, prov:string) {
 const {label_id, bundle, source, translation, version, provenance}=target;
 if(clean===translation) return {id:label_id,unchanged:true,version,provenance};
 let rid=await query("select id from public.mirsa_runtime_reviews where label_id=:'id'::uuid and kind='review' and candidate=:'value' and status='pending' order by created_at desc limit 1;",{id:label_id,value:clean});
 if(!rid) rid=await query("insert into public.mirsa_runtime_reviews(label_id,kind,candidate) values(:'id'::uuid,'review',:'value') on conflict do nothing returning id;",{id:label_id,value:clean});
 if(!rid){
  // A review row with this exact candidate already exists but is not
  // pending (approved/superseded): the (label_id, candidate) unique index
  // forbids opening another one, so say so instead of failing obscurely.
  const prior=await query("select row_to_json(t) from (select id, status from public.mirsa_runtime_reviews where label_id=:'id'::uuid and kind='review' and candidate=:'value' order by created_at desc limit 1) t;",{id:label_id,value:clean});
  if(prior){ const p=JSON.parse(prior); throw Error(`cannot reopen review for '${source}': this exact translation was already reviewed (review ${p.id}, ${p.status})`); }
  throw Error(`could not open a review row for '${source}' (unique review conflict)`);
 }
 const out=await query(`select public.${reviewFn}(:'rid'::uuid,:'expected'::bigint,:'value');`,{rid,expected:String(expected),value:clean});
 let unified=true;
 try{
  await query("update public.mirsa_runtime_labels set translation=:'value',provenance=:'prov',version=version+1,resolved_at=clock_timestamp() where bundle_id=:'bundle' and source=:'source' and id<>:'id'::uuid and (translation is distinct from :'value' or provenance is distinct from :'prov'); update public.mirsa_runtime_reviews r set status='superseded',reviewed_at=clock_timestamp() from public.mirsa_runtime_labels l where r.label_id=l.id and r.status='pending' and l.bundle_id=:'bundle' and l.source=:'source' and l.id<>:'id'::uuid;",{value:clean,prov,bundle,source,id:label_id});
 }catch(e){
  // The correction itself applied; only the cross-label unify failed.
  unified=false;
  console.error(`warning: correction for '${source}' applied, but the cross-label unify failed: ${e instanceof Error?e.message:e}`);
 }
 const result=JSON.parse(out); result.unified=unified; return result;
}
// Batch review: reads [{id, expected, translation}] from stdin, resolves
// each entry exactly like resolve (a bad entry fails alone, never the
// batch), and prints [{id, ok, result?|error?}]. One SSH call per batch
// instead of one resolve call per entry.
async function submitBatch(reviewFn:string, prov:string) {
 const raw=await new Response(Deno.stdin.readable).text();
 let items: Array<{id: string, expected: number, translation: string}>;
 try { items=JSON.parse(raw); } catch { throw Error('invalid JSON input'); }
 if(!Array.isArray(items) || !items.length || items.length>64) throw Error('expected 1-64 entries');
 const results=[];
 for(const item of items){
  const {id,expected,translation:value}=item??{};
  try{ results.push({id,ok:true,result:await resolveEntry(id,expected,value,reviewFn,prov)}); }
  catch(e){ results.push({id:id??null,ok:false,error:e instanceof Error?e.message:'submit failed'}); }
 }
 console.log(JSON.stringify(results));
}
switch(Deno.args[0]) {
 case 'list': {
  // Labels/candidates are fetched privately, never added to event metadata.
  // Muse pulls from the start (visible-first); Kat pulls from the end with
  // `list tail` (least visible, newest first). `list <uuid>` is unchanged.
  const arg=Deno.args[1];
  if(arg==='tail'){
   console.log(await query("select coalesce(json_agg(q),'[]'::json) from (select r.id,r.kind,r.candidate,l.user_id,l.bundle_id,l.revision,l.source,l.translation,l.version,l.provenance from public.mirsa_runtime_reviews r join public.mirsa_runtime_labels l on l.id=r.label_id where r.status='pending' order by (l.source ~ '[A-Za-zÀ-ÖØ-öø-ÿ]{2,}') asc, r.created_at desc, r.id desc limit 64) q;"));
   break;
  }
  const id=arg;if(id&&!uuid.test(id))throw Error("expected a review UUID or 'tail'");
  const filter=id?" and r.id=:'id'::uuid":"";
  // Visible UI strings first (a real word of >= 2 letters), fragments last:
  // a fresh signing's visible texts must be translated within the first
  // minute, and fragments never reach the queue any more, so the queue
  // stays short enough for that.
  console.log(await query("select coalesce(json_agg(q),'[]'::json) from (select r.id,r.kind,r.candidate,l.user_id,l.bundle_id,l.revision,l.source,l.translation,l.version,l.provenance from public.mirsa_runtime_reviews r join public.mirsa_runtime_labels l on l.id=r.label_id where r.status='pending'"+filter+" order by (l.source ~ '[A-Za-zÀ-ÖØ-öø-ÿ]{2,}') desc, r.created_at, r.id limit 64) q;",id?{id}:{}));
  break;
 }
 case 'resolve': {
  // Single Kat review (provenance kat). Also accepts a label UUID: see
  // resolveEntry, which opens a review row for an already-translated label.
  const [_,id,expected,value]=Deno.args;
  console.log(JSON.stringify(await resolveEntry(id,expected,value,'mirsa_runtime_review','kat')));
  break;
 }
 case 'submit': {
  // Batch Muse review (provenance muse): see submitBatch.
  await submitBatch('mirsa_runtime_review_muse','muse');
  break;
 }
 case 'submit-kat': {
  // Batch Kat review (provenance kat): exactly like submit, but resolves
  // through mirsa_runtime_review, for Kat's batch corrections of pending
  // rows (and, via a label UUID, of already-translated labels).
  await submitBatch('mirsa_runtime_review','kat');
  break;
 }
 case 'emit': {
  const url=new URL(Deno.env.get('RUNTIME_TRANSLATION_EVENT_INGRESS')||'');
  const token=Deno.env.get('RUNTIME_TRANSLATION_EVENT_HOOK_TOKEN')||'';
  if(url.protocol!=='http:'||!['127.0.0.1','localhost'].includes(url.hostname)||url.pathname!=='/internal/translation'||url.search||url.hash||url.username||url.password||token.length<32)throw Error('reviewed local relay ingress required');
  // Snapshot stable batches under an operator lock before any network effect. Pending batches replay
  // unchanged after crashes, even if Kat changes a label while the relay is unavailable.
  const batches=JSON.parse(await query(`
begin;
do $$ begin perform pg_advisory_xact_lock(81258925); end $$;
insert into public.mirsa_runtime_batches(kind,entries)
select kind,jsonb_agg(jsonb_build_object('queue_id',id,'user_id',user_id,'bundle_id',bundle_id,'revision',revision,'version',version,'kind',kind,'source',source,'candidate',candidate) order by created_at,id)
from (
 select r.*,l.user_id,l.bundle_id,l.revision,l.source,(row_number() over(partition by r.kind order by r.created_at,r.id)-1)/32 as grp
 from public.mirsa_runtime_reviews r join public.mirsa_runtime_labels l on l.id=r.label_id
 where r.status='pending' and r.notified_at is null
 and not exists(select 1 from public.mirsa_runtime_batches b,jsonb_array_elements(b.entries) e where e->>'queue_id'=r.id::text)
 order by r.created_at,r.id limit 256
) q group by kind,grp;
select coalesce(json_agg(q),'[]'::json) from (select id as batch_id,entries from public.mirsa_runtime_batches where notified_at is null order by created_at,id limit 8) q;
commit;`));
  let emitted=0,batchCount=0;
  for(const batch of batches){
   const r=await fetch(url,{method:'POST',redirect:'error',signal:AbortSignal.timeout(4000),headers:{authorization:'Bearer '+token,'content-type':'application/json'},body:JSON.stringify(translationEventMetadata(batch))});
   if(r.status!==202)throw Error('translation wake not accepted; batch kept');
   const receipt=await r.json();
   if(receipt.eventId!=='trn_'+batch.batch_id)throw Error('invalid relay receipt');
   await query("begin; update public.mirsa_runtime_reviews set notified_at=clock_timestamp() where id in(select (e->>'queue_id')::uuid from public.mirsa_runtime_batches b,jsonb_array_elements(b.entries) e where b.id=:'id'::uuid); update public.mirsa_runtime_batches set notified_at=clock_timestamp() where id=:'id'::uuid; commit;",{id:batch.batch_id});
   emitted+=batch.entries.length;batchCount++;
  }
  console.log(JSON.stringify({emitted,batches:batchCount}));break;
 }
 case 'prune': {
  await query("delete from public.mirsa_runtime_ip_audit where seen_at<clock_timestamp()-interval '24 hours'; delete from public.mirsa_runtime_batches where notified_at<clock_timestamp()-interval '30 days'; delete from public.mirsa_runtime_labels l where created_at<clock_timestamp()-interval '30 days' and not exists(select 1 from public.mirsa_runtime_caps c where c.user_id=l.user_id and c.bundle_id=l.bundle_id and c.revision=l.revision and not c.revoked and c.expires_at>clock_timestamp());");
  console.log('{"pruned":true}');break;
 }
 default:throw Error('expected list, resolve, submit, submit-kat, emit or prune');
}
