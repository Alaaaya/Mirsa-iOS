const assert=require("node:assert/strict"),fs=require("node:fs"),vm=require("node:vm");
const src=fs.readFileSync(require("node:path").join(__dirname,"../web/api.js"),"utf8");
function adapter(token="a".repeat(43)){
 const calls=[],clean=[];const c={module:{exports:{}},URLSearchParams,
  location:{hash:"#token="+token,pathname:"/"},history:{replaceState:(...v)=>clean.push(v)},
  fetch:async(p,o)=>{calls.push([p,o]);return {ok:true,json:async()=>({ok:true})}}};
 vm.runInNewContext(src,c);return {api:c.module.exports,calls,clean,c};
}
(async()=>{
 const x=adapter();await x.api.state();await x.api.step("download",{app:"mirsa",channel:"stable"});
 assert.equal(x.calls[0][1].headers.Authorization,"Bearer "+"a".repeat(43));
 assert.equal(x.calls[0][1].credentials,"omit");assert.equal(x.calls[0][1].redirect,"error");
 assert.equal(x.calls[1][1].headers["Content-Type"],"application/json");
 assert.equal(x.clean[0][2],"/");assert.equal(x.calls[1][0],"/api/download");
 assert(!src.includes("localStorage"));assert(!src.includes("sessionStorage"));
 const missing=adapter("");await assert.rejects(missing.api.state(),e=>e.code==="session_missing");
 assert.equal(missing.calls.length,0);
 await assert.rejects(x.api.step("../evil",{}),e=>e.code==="invalid_route");
 x.c.fetch=async()=>{throw Error("network")};await assert.rejects(x.api.state(),e=>e.code==="unreachable");
 const y=adapter();y.c.fetch=async()=>({ok:false,status:501,json:async()=>({ok:false,error:{code:"not_implemented"}})});
 await assert.rejects(y.api.step("apple",{}),e=>e.code==="not_implemented");
 console.log("adapter security tests passed");
})().catch(e=>{console.error(e);process.exitCode=1});
