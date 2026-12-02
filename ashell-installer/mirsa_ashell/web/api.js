"use strict";
/* Same-origin loopback API. Token exists in memory only, never storage. */
const Api=(()=>{
 let token="";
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
  if(typeof history!=="undefined")history.replaceState(null,"",location.pathname);
 }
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
 return {state:()=>req("state"),step:(n,b)=>req(n,b||{}),progress:()=>req("progress"),logs:()=>req("logs")};
})();
if(typeof module!=="undefined")module.exports=Api;
