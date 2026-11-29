import test from 'node:test';
import assert from 'node:assert/strict';
import {validate,safeText,scopeAllowed,filterTranslations,providerConfig,readBounded,newToken,digest,translationRejection,unsafeTextReason} from './logic.mjs';
const base = {action:'missing',bundleId:'com.example.app',revision:'a'.repeat(64),consent:true,items:[{id:'s0',text:'设置 %@'}]};
const rejects = (patch,code) => assert.throws(()=>validate({...base,...patch}),new RegExp(code));
test('valid scoped CJK and extracted dictionary',()=>{
 assert.equal(validate(base).chars,5);
 assert.equal(validate({...base,action:'dictionary',items:[{id:'s1',text:'Settings'}]}).chars,8);
 assert.equal(validate({installationId:'11111111-1111-4111-8111-111111111111',action:'issue',bundleId:base.bundleId,revision:base.revision,consent:true}).chars,0);
});
test('consent, unknown fields, invalid actions and request identity',()=>{
 rejects({consent:false},'consent'); rejects({userId:'other'},'bad_fields');
 rejects({action:'foo'},'bad_action'); rejects({bundleId:'x'},'bad_bundle');
 rejects({revision:'../../secret'},'bad_revision'); rejects({revision:'A'.repeat(64)},'bad_revision');
 rejects({items:[]},'bad_items');
 rejects({items:[{id:'__proto__!',text:'设置'}]},'bad_item');
 rejects({items:[{id:'x',text:'设置'},{id:'x',text:'设置'}]},'bad_item');
});
test('bounded sizes and items prevent bulk exfil',()=>{
 rejects({items:Array.from({length:17},(_,i)=>({id:'x'+i,text:'设置'}))},'bad_items');
 // No length cap any more, on the source or the translation: a 1025-char
 // label validates, and so does a 5000-char one; only the per-request total
 // (16384 chars for dictionary, 2048 for missing) still bounds a batch.
 assert.equal(validate({...base,items:[{id:'x',text:'设'.repeat(257)}]}).items.length,1);
 assert.equal(validate({...base,items:[{id:'x',text:'设'.repeat(1025)}]}).items.length,1);
 // Dictionary batches allow 16384 chars per request (missing keeps 2048):
 // a 5000/9000-char item validates there, a 17000-char one is too large.
 assert.equal(validate({...base,action:'dictionary',items:[{id:'x',text:'设'.repeat(5000)}]}).items.length,1);
 assert.equal(validate({...base,action:'dictionary',items:[{id:'x',text:'Settings '.repeat(1000).trim()}]}).items.length,1);
 rejects({action:'dictionary',items:[{id:'x',text:'设'.repeat(17000)}]},'too_large');
 rejects({items:Array.from({length:16},(_,i)=>({id:'x'+i,text:'设'.repeat(256)}))},'too_large');
});
test('refresh accepts pagination cursor and limit, rejects bad ones',()=>{
 const refresh = {action:'refresh',bundleId:base.bundleId,revision:base.revision,consent:true};
 assert.equal(validate(refresh).chars,0);
 assert.equal(validate({...refresh,cursor:null,limit:5000}).chars,0);
 assert.equal(validate({...refresh,cursor:'11111111-1111-4111-8111-111111111111',limit:100}).chars,0);
 const bad = (patch,code) => assert.throws(()=>validate({...refresh,...patch}),new RegExp(code));
 bad({cursor:'not-a-uuid'},'bad_cursor');
 bad({limit:0},'bad_limit');
 bad({limit:10001},'bad_limit');
 bad({limit:1.5},'bad_limit');
 bad({limit:'5000'},'bad_limit');
 bad({items:[]},'bad_fields');
});
test('private data and secrets rejected wholesale, never echoed to model',()=>{
 for(const text of ['设置 a@b.de','设置 https://example.com','设置 www.foo.io','设置 123456789','设置 +49 (179) 2298195','设置 password: foo','设置 密码：foo','设置 sk-abcdefghijklmnopqrstuvwxyz','设置 eyJabcdefghijklmnopqrstuvwxyz','设置 /Users/alaa/private','设置 file:///foo','设置 \u0000','设置 \u202eabc','设置 '+ 'a'.repeat(45)]) {
   assert.equal(safeText(text),false,text); rejects({items:[{id:'s0',text}]},'unsafe_text');
 }
});
test('runtime queue accepts Latin UI labels: no CJK gate, dates/slashes are ordinary text',()=>{
 const latin = {action:'missing',bundleId:'com.example.app',revision:'a'.repeat(64),consent:true,items:[{id:'s0',text:'Welcome back'},{id:'s1',text:'On/Off'},{id:'s2',text:'10.10.2026'},{id:'s3',text:'Settings %@'}]};
 assert.equal(validate(latin).items.length,4);
 for (const text of ['Enter your password','user@example.com','sk-abcdefghijklmnop1234','C:\\Users\\alaa\\secret','api_key: abc']) {
   assert.throws(()=>validate({...latin,items:[{id:'s0',text}]}),/unsafe_text/,text);
 }
});
test('capability scope checks reject cross app/revision expiry revocation and invalid date',()=>{
 const cap = {revoked:false,bundle_id:base.bundleId,revision:base.revision,expires_at:new Date(2000).toISOString()};
 assert.equal(scopeAllowed(cap,base,1000),true);
 for(const change of [{bundle_id:'com.evil.app'},{revision:'b'.repeat(64)},{revoked:true},{expires_at:new Date(1000).toISOString()},{expires_at:'invalid'}])
  assert.equal(scopeAllowed({...cap,...change},base,1000),false);
 assert.equal(scopeAllowed(null,base),false);
});
test('translations preserve printf order/multiset and return only requested safe Arabic',()=>{
 assert.deepEqual({...filterTranslations(base.items,{s0:'الإعدادات %@',evil:'x'})},{s0:'الإعدادات %@'});
 for (const out of ['الإعدادات','设置 %@','Settings %@','الإعدادات %@ https://x.com']) assert.equal(Object.keys(filterTranslations(base.items,{s0:out})).length,0);
 assert.equal(Object.keys(filterTranslations([{id:'x',text:'设置 %d %@'}],{x:'إعداد %@ %d'})).length,0);
 assert.equal(Object.keys(filterTranslations([{id:'x',text:'设置 {name}'}],{x:'إعداد {name}'})).length,1);
});
test('translation rejection names the exact failing rule',()=>{
 assert.equal(translationRejection('Settings','الإعدادات'),null);
 assert.equal(translationRejection('Settings %@','الإعدادات %@'),null);
 assert.equal(translationRejection('Item %d %@','عنصر %d %@'),null);
 assert.equal(translationRejection('Settings','Settings'),'contains no Arabic text');
 assert.equal(translationRejection('Settings','الإعدادات 设置'),'contains CJK characters');
 assert.equal(translationRejection('Settings %@','الإعدادات'),"placeholders changed: missing placeholder '%@'");
 assert.equal(translationRejection('Settings','الإعدادات %@'),"placeholders changed: extra placeholder '%@'");
 assert.equal(translationRejection('Item %d %@','عنصر %@ %d'),'placeholders reordered (source order: %d, %@; translation order: %@, %d)');
 assert.equal(translationRejection('Settings','الإعدادات https://x.com'),'contains a URL or mailto link');
 assert.equal(translationRejection('Settings','الإعدادات user@example.com'),'contains an email address');
 assert.equal(translationRejection('Settings','الإعدادات 1234567'),'contains a run of 7+ consecutive digits (phone/ID-like)');
 assert.equal(translationRejection('Settings','الإعدادات password: x'),"contains the word 'password' followed by ':' or '=' (credential/personal-data word)");
 assert.equal(translationRejection('Settings',''),'empty translation');
 assert.equal(translationRejection('Settings',null),'not a string');
 assert.equal(translationRejection('Settings','a'.repeat(1025)),'contains a 40+ character token-like run');
 // No length cap on translations any more (the 1024 cap is gone): a long
 // Arabic translation passes, and only the 4000-char operator-review guard
 // still rejects an over-long one.
 assert.equal(translationRejection('Settings','الإعدادات'.repeat(300)),null);
 assert.equal(translationRejection('Settings','الإعدادات'.repeat(600)),'longer than 4000 characters');
 assert.equal(translationRejection(null,'الإعدادات'),null);
 assert.equal(translationRejection(null,'Settings'),'contains no Arabic text');
 assert.equal(unsafeTextReason('hello'),null);
 assert.equal(unsafeTextReason('https://x.com'),'contains a URL or mailto link');
 // The diagnostic agrees with filterTranslations on every case above:
 // a null rejection is exactly a kept translation, and vice versa.
 for (const [src,out] of [['Settings','الإعدادات'],['Settings %@','الإعدادات %@'],['Settings','Settings'],['Settings %@','الإعدادات'],['Item %d %@','عنصر %@ %d'],['Settings','الإعدادات https://x.com']]) {
   const kept = Object.keys(filterTranslations([{id:'s',text:src}],{s:out})).length === 1;
   assert.equal(translationRejection(src,out) === null, kept, src + ' -> ' + out);
 }
});
test('configuration fail closed with no weak or implicit model, no unapproved host',()=>{
 const cfg = {RUNTIME_LLM_MODEL:'gemini-2.5-flash',RUNTIME_LLM_API_KEY:'test',RUNTIME_LLM_BASE_URL:'https://generativelanguage.googleapis.com/v1beta/openai',RUNTIME_STRONG_MODELS:'gemini-2.5-flash',RUNTIME_PROVIDER_ORIGINS:'https://generativelanguage.googleapis.com'};
 const load = o => providerConfig(k=>({...cfg,...o})[k]);
 assert.equal(load({}).model,'gemini-2.5-flash');
 for(const model of ['openai/gpt-oss-120b','qwen/qwen3.8-27b','gemini-2.5-pro','flash','model-lite','x-mini','x-nano','small','weak','']) assert.throws(()=>load({RUNTIME_LLM_MODEL:model,RUNTIME_STRONG_MODELS:model}),/not_configured/);
 for(const url of ['http://provider.example','https://evil.example','https://user:pass@provider.example','https://provider.example?q=x']) assert.throws(()=>load({RUNTIME_LLM_BASE_URL:url}),/not_configured/);
 assert.throws(()=>load({RUNTIME_LLM_MODEL:'not-approved'}),/not_configured/);
 assert.throws(()=>load({RUNTIME_LLM_API_KEY:''}),/not_configured/);
});
test('provider falls back to conventional key name and pinned route when RUNTIME_* vars are absent',()=>{
 const bare = o => providerConfig(k=>({...o})[k]);
 const only = bare({GEMINI_API_KEY:'gemini-key'});
 assert.equal(only.model,'gemini-2.5-flash');
 assert.equal(only.key,'gemini-key');
 assert.equal(only.url,'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions');
 assert.equal(bare({LLM_API_KEY:'llm-key'}).key,'llm-key');
 assert.throws(()=>bare({}),/not_configured/);
 assert.throws(()=>bare({GEMINI_API_KEY:'k',RUNTIME_STRONG_MODELS:'gemini-2.5-pro'}),/not_configured/);
 assert.throws(()=>bare({GEMINI_API_KEY:'k',RUNTIME_LLM_MODEL:'gemini-2.5-pro',RUNTIME_STRONG_MODELS:'gemini-2.5-pro'}),/not_configured/);
});
test('stream reader caps actual bytes even without Content-Length',async()=>{
 assert.equal(await readBounded(new Response('hello').body,5),'hello');
 await assert.rejects(readBounded(new Response('你好').body,5),/too_large/);
 const controller = new AbortController(); controller.abort();
 await assert.rejects(readBounded(new Response('a').body,5,controller.signal),/timeout/);
});
test('opaque token entropy format and only digests persist',async()=>{
 const a = newToken(),b = newToken(); assert.match(a,/^mrt1\.[0-9a-f]{64}$/); assert.notEqual(a,b);
 assert.match(await digest(a),/^[0-9a-f]{64}$/); assert.notEqual(await digest(a),await digest(b));
});
