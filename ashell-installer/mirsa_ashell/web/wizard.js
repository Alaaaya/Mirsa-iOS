"use strict";
const T={ar:{title:"مرسى من جهازك",prep:"نسخة تحضير، مو مثبّت جاهز",version:"الإصدار",
 subtitle:"الربط وتسجيل الدخول والتوقيع والتثبيت مو منفّذين بهالنسخة. ما رح نطلب كلمة سر أو رمز اقتران قبل ما يصير المسار جاهز.",
 blocked:"المثبّت المحلي مو متصل أو الجلسة انتهت. سكّر الصفحة وافتحها من أمر mirsa داخل a-Shell.",
 reconnecting:"جارٍ إعادة الاتصال بالسيرفر المحلي…",
 steps:["الاقتران","الجهاز","حساب Apple","التنزيل","التوقيع","التثبيت"],
 unavail:"غير جاهز",ready:"متوفر",download:"نزّل Mirsa وتحقق من بصمته",downloading:"جارٍ التنزيل والتحقق…",
 checked:"تم التحقق من التنزيل وهوية Mirsa. التطبيق لسه مو موقّع أو مثبّت.",
 stable:"الإصدار المستقر فقط",next:"بالمرة الجاية اكتب mirsa داخل a-Shell.",
 checklist:"قبل تجربة المسار الكامل",checks:["فعّل وضع المطور","وصّل LocalDevVPN وأنت على Wi-Fi","اسمح بالوصول للشبكة المحلية","خلّي a-Shell مفتوح"],
 handoff:"تنسيق النقل الموجود في Setup مدعوم بالمصدر، بس النقل التلقائي الحقيقي والتجديد من Mirsa مو جاهزين هون. النقل القديم بيضمّن بيانات الدخول بالنسخة الخاصة المؤقتة، مو بملف عام.",
 pip:"Picture in Picture مو مدعوم بهالنسخة. الصفحة ما بتضمن تشغيل a-Shell بالخلفية.",err:"فشل الطلب المحلي",retry:"إعادة الاتصال"},
 en:{title:"Mirsa, from your device",prep:"Preparation build, not a working installer",version:"Version",
 subtitle:"Pairing, Apple sign-in, signing and installation are not implemented in this build. No password or pairing code is requested before the real path is ready.",
 blocked:"Local installer unavailable or session expired. Close this page and reopen with mirsa in a-Shell.",
 reconnecting:"Reconnecting to the local server…",
 steps:["Pairing","Device","Apple ID","Download","Sign","Install"],unavail:"Not ready",ready:"Available",
 download:"Download Mirsa and verify its digest",downloading:"Downloading and checking…",
 checked:"Download and Mirsa identity verified. The app is not signed or installed yet.",
 stable:"Stable release only",next:"Next time, just type mirsa in a-Shell.",
 checklist:"Before testing the complete path",checks:["Enable Developer Mode","Connect LocalDevVPN on Wi-Fi","Allow Local Network access","Keep a-Shell open"],
 handoff:"The existing Setup transfer format is supported in source, but actual automatic handoff and Mirsa self-refresh are not ready here. The legacy flow embeds account credentials only in a private temporary build, never a public artifact.",
 pip:"Picture in Picture is unavailable in this build. This page does not keep a-Shell running in the background.",err:"Local request failed",retry:"Reconnect"}};
let lang="ar",state=null,busy=false,note=null,reconnecting=false;
const names=["pairing","device","apple","download","sign","install"];
const $=s=>document.querySelector(s),view=$("#view");
const t=k=>T[lang][k];
function el(tag,attrs,...children){const e=document.createElement(tag);
 for(const [k,v] of Object.entries(attrs||{})){
  if(k==="on")Object.assign(e,v);
  else if(typeof v==="boolean"){if(v)e.setAttribute(k,"")}
  else if(v!=null)e.setAttribute(k,v);
 }
 for(const c of children.flat())if(c!=null)e.append(c.nodeType?c:document.createTextNode(String(c)));
 return e;
}
function buildLine(s){const b=s&&s.build||{};let out="";
 if(b.head)out+=" · head "+String(b.head).slice(0,7);
 if(b.payload)out+=" · payload "+String(b.payload).slice(0,7);
 return out;}
function render(){
 document.documentElement.lang=lang;view.dir=lang==="ar"?"rtl":"ltr";
 $("#lang").textContent=lang==="ar"?"EN":"ع";$("#back").hidden=true;
 $("#prog").replaceChildren(...names.map(k=>el("i",{class:state&&state.steps[k]==="done"?"on":""})));
 view.replaceChildren();
 if(!state){view.append(el("div",{class:"card",role:"alert"},el("h1",{},t("title")),
  el("p",{},reconnecting?t("reconnecting"):t("blocked")),
  el("button",{class:"btn",disabled:reconnecting,on:{onclick:reconnect}},t("retry"))));return;}
 const caps=state.capabilities.steps||{};
 const list=el("div",{class:"steps","aria-label":t("prep")},names.map((k,n)=>
  el("p",{},T[lang].steps[n]+" · "+(caps[k]?t("ready"):t("unavail")))));
 const dlBusy=busy||state.download_status==="downloading";
 view.append(el("div",{class:"card"},el("small",{},t("version")+" ",el("span",{dir:"ltr"},state.version+buildLine(state))),
  el("h1",{},t("title")),el("p",{class:"msg er",role:"status"},t("prep")),el("p",{},t("subtitle")),list,
  el("button",{class:"btn",disabled:dlBusy||!caps.download,on:{onclick:download}},dlBusy?t("downloading"):t("download")),
  el("small",{},t("stable")),note?el("p",{class:"msg "+(note.ok?"ok":"er"),role:"status"},note.text):null));
 view.append(el("div",{class:"card"},el("h2",{},t("checklist")),T[lang].checks.map(c=>el("p",{},c)),
  el("p",{},t("next")),el("p",{},t("handoff")),el("small",{},t("pip"))));
}
async function load(){try{state=await Api.state()}catch(_){state=null}render()}
async function reconnect(){
 // Retry /api/state every second until the server answers (it may have
 // been suspended by iOS and just resumed), then render the page.
 if(reconnecting)return;reconnecting=true;render();
 try{state=await Api.reconnect(60);note=null}
 catch(_){state=null}
 reconnecting=false;render();
 if(state&&state.download_status==="downloading")pollDownload();
}
async function pollDownload(){
 // The download runs on the server; poll /api/state until it finishes,
 // so a suspended page resumes the download state instead of losing it.
 while(true){
  await new Promise(r=>setTimeout(r,1000));
  try{state=await Api.state()}catch(_){state=null;render();return}
  if(state.download_status==="done"){note={ok:true,text:t("checked")};busy=false;render();return}
  if(state.download_status==="failed"){note={ok:false,text:t("err")};busy=false;render();return}
  render();
 }
}
async function download(){if(busy||!state||!state.capabilities.steps.download)return;
 busy=true;note=null;render();
 try{await Api.step("download",{app:"mirsa",channel:"stable"});pollDownload()}
 catch(e){note={ok:false,text:(lang==="ar"?e.message_ar:e.message)||t("err")};busy=false;render()}
}
$("#lang").onclick=()=>{lang=lang==="ar"?"en":"ar";note=null;render()};
/* iOS suspends a-Shell in the background. When the page comes back,
   reconnect automatically (every second until the server answers) or,
   if already connected, refresh once so a download that finished while
   away shows up. */
function onReturn(){if(document.hidden)return;if(!state)reconnect();else load().then(()=>{if(state&&state.download_status==="downloading")pollDownload()})}
if(typeof document!=="undefined"){document.addEventListener("visibilitychange",onReturn)}
if(typeof window!=="undefined"){window.addEventListener("focus",onReturn)}
load().then(()=>{if(state&&state.download_status==="downloading")pollDownload()});
