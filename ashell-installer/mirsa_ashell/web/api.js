"use strict";
/* Same-origin loopback API. The token is kept in storage (sessionStorage
   first, localStorage as fallback) so a reload — or a-Shell being
   suspended by iOS and resumed — does not lose the session. The server
   restores the same token and port across restarts (see api.py), so the
   stored token reconnects to the same address. */
const Api=(()=>{
 const KEY="mirsa-token";
 let token="";
 function store(t){try{sessionStorage.setItem(KEY,t)}catch(_){}try{localStorage.setItem(KEY,t)}catch(_){}}
 function recall(){try{const t=sessionStorage.getItem(KEY);if(t)return t}catch(_){}
  try{return localStorage.getItem(KEY)||""}catch(_){return ""}}
 if(typeof location!=="undefined"){
  // Token may arrive as a query (?token=...), a fragment (#token=...), or
  // an encoded path (/%23token=...) when the navigator percent-encodes '#'.
  const qs=new URLSearchParams(location.search);
  token=qs.get("token")||"";
  if(!token)token=new URLSearchParams(location.hash.slice(1)).get("token")||"";
  if(!token){
   const pm=location.pathname.match(/^\/(?:%23|#)token=([A-Za-z0-9_-]+)/);
   if(pm)token=pm[1];
  }
  if(token)store(token);
  else token=recall();
  if(typeof history!=="undefined")history.replaceState(null,"",location.pathname);
 }
 const sleep=ms=>new Promise(r=>setTimeout(r,ms));
 async function req(path,body){
  if(!/^[a-z-]+$/.test(path))throw {code:"invalid_route"};
  if(!/^[A-Za-z0-9_-]{40,80}$/.test(token))throw {code:"session_missing"};
  const o={method:body===undefined?"GET":"POST",credentials:"omit",cache:"no-store",
   redirect:"error",referrerPolicy:"no-referrer",headers:{Authorization:"Bearer "+token}};
  if(body!==undefined){o.headers["Content-Type"]="application/json";o.body=JSON.stringify(body)}
  let r;try{r=await fetch("/api/"+path,o)}catch(_){throw {code:"unreachable"}}
  let j;try{j=await r.json()}catch(_){}
  if(!r.ok||!j||j.ok===false)throw (j&&j.error)||{code:"http_"+r.status};return j;
 }
 async function reconnect(maxSeconds){
  // Retry /api/state every second until the server answers (it may have
  // been suspended by iOS and just resumed), or the budget runs out.
  const budget=(maxSeconds===undefined?60:maxSeconds)*1000,started=Date.now();
  let last=null;
  while(Date.now()-started<budget){
   try{return await req("state")}catch(e){last=e;
    if(e&&e.code&&e.code!=="unreachable"&&e.code!=="http_0")throw e;
    await sleep(1000)}
  }
  throw last||{code:"unreachable"};
 }
 return {state:()=>req("state"),step:(n,b)=>req(n,b||{}),progress:()=>req("progress"),logs:()=>req("logs"),reconnect};
})();
if(typeof module!=="undefined")module.exports=Api;
