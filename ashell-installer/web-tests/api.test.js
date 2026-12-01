const Api=require("../web/api.js");const assert=require("assert");
global.fetch=async(p,o)=>({ok:true,json:async()=>({ok:true,csrf:"tok",p,h:o.headers})});
(async()=>{await Api.state();const r=await Api.step("pairing",{code:"123456"});assert.equal(r.h["X-CSRF-Token"],"tok");
global.fetch=async()=>{throw 1};try{await Api.state();assert.fail()}catch(e){assert.equal(e.code,"unreachable")}console.log("ok")})();