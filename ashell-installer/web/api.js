"use strict";
/* Adapter for the local Mirsa a-Shell handler (same origin, loopback).
 Contract (proposed, backend must confirm):
 GET  /api/state -> {csrf, lang?, capabilities:{apps:[{id,name,available}],channels:{stable:bool,nightly:bool},custom_ipa:bool},
        steps:{pairing,device,apple,download,sign,install}: "todo"|"active"|"done"|"error", message?}
 POST /api/<step> JSON body, header X-CSRF-Token. Steps: pairing{code}, device{}, apple{apple_id,password,code?},
        download{app,channel,url?}, sign{}, install{}
 Response {ok:bool, error?:{code,message}, need_2fa?:bool, progress?:0..1}
 GET /api/progress -> {step, progress, message}
 No fake data: if unreachable, ui shows a blocked state. */
const Api=(()=>{let csrf=null;
async function req(path,body){const o={method:body===undefined?"GET":"POST",credentials:"same-origin",cache:"no-store",headers:{}};
 if(body!==undefined){o.headers["Content-Type"]="application/json";o.headers["X-CSRF-Token"]=csrf||"";o.body=JSON.stringify(body)}
 let r;try{r=await fetch("/api/"+path,o)}catch(e){throw {code:"unreachable"}}
 let j=null;try{j=await r.json()}catch(e){}
 if(!r.ok||!j||j.ok===false)throw (j&&j.error)||{code:"http_"+r.status};return j}
return{async state(){const s=await req("state");csrf=s.csrf;return s},step:(n,b)=>req(n,b||{}),progress:()=>req("progress")}})();
if(typeof module!=="undefined")module.exports=Api;