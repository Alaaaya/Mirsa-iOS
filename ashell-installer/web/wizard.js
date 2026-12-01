"use strict";
const T={ar:{back:"رجوع",steps:["ملف الاقتران","ربط الجهاز","حساب Apple","التنزيل","التوقيع","التثبيت"],
 blocked:"ما قدرت اتصل بالمثبّت المحلي. تأكد إنه شغّال في a-Shell وافتح الصفحة من جديد.",
 pairT:"ملف الاقتران",pairD:"فعّل وضع المطور، شغّل LocalDevVPN، وادخل رمز الاقتران من ٦ أرقام.",code:"رمز الاقتران",next:"التالي",
 devT:"ربط الجهاز",devD:"رح نتأكد إن الجهاز معروف عبر النفق.",check:"تحقق",
 appT:"حساب Apple",appD:"بيانات الدخول بتروح مباشرة من هالمثبّت المحلي لـ Apple، وما بتنحفظ.",id:"Apple ID",pw:"كلمة السر",c2:"رمز التحقق",
 dlT:"اختر التطبيق",dlD:"اختر التطبيق والقناة.",dl:"نزّل",signT:"التوقيع",signD:"توقيع التطبيق بحسابك.",sign:"وقّع",
 inT:"التثبيت",inD:"تثبيت التطبيق على جهازك.",inst:"ثبّت",done:"تمّ",unavail:"غير متوفر بعد",stable:"مستقر",nightly:"نايتلي",custom:"ملف .ipa مخصص",url:"رابط .ipa (https)",
 err:"صار خطأ"},
en:{back:"Back",steps:["Pairing","Device","Apple ID","Download","Sign","Install"],
 blocked:"Can't reach the local installer. Make sure it is running in a-Shell and reload.",
 pairT:"Pairing file",pairD:"Enable Developer Mode, start LocalDevVPN, and enter the 6-digit pairing code.",code:"Pairing code",next:"Next",
 devT:"Link device",devD:"We'll confirm the device is recognised over the tunnel.",check:"Check",
 appT:"Apple ID",appD:"Credentials go straight from this local installer to Apple and are never stored.",id:"Apple ID",pw:"Password",c2:"Verification code",
 dlT:"Choose app",dlD:"Pick the app and channel.",dl:"Download",signT:"Sign",signD:"Sign the app with your account.",sign:"Sign",
 inT:"Install",inD:"Install the app on your device.",inst:"Install",done:"Done",unavail:"Not available yet",stable:"Stable",nightly:"Nightly",custom:"Custom .ipa",url:".ipa URL (https)",
 err:"Something went wrong"}};
let lang="ar",st=null,i=0,sel={app:"mirsa",channel:"stable"},note=null,need2fa=false,busy=false;
const $=s=>document.querySelector(s),view=$("#view"),N=["pairing","device","apple","download","sign","install"];
const t=k=>T[lang][k];
function el(tag,a,...c){const e=document.createElement(tag);for(const k in a||{})k==="on"?Object.assign(e,a.on):e.setAttribute(k,a[k]);
 for(const x of c.flat())if(x!=null)e.append(x.nodeType?x:document.createTextNode(x));return e}
function msg(){return note?el("div",{class:"msg "+note.k,role:"alert"},note.t):null}
function field(l,type,id,ac){return el("div",{},el("label",{for:id},l),el("input",{id,type,autocomplete:ac||"off",autocapitalize:"off",spellcheck:"false",dir:"auto"}))}
async function run(name,body,after){if(busy)return;busy=true;note=null;render();
 try{const r=await Api.step(name,body);if(r.need_2fa){need2fa=true}else{if(after)after(r);i=Math.min(i+1,5)}}
 catch(e){note={k:"er",t:e.code==="unreachable"?t("blocked"):(e.message||t("err"))}}
 busy=false;render()}
function render(){document.documentElement.lang=lang;$("#back").hidden=i===0;$("#back").setAttribute("aria-label",t("back"));
 $("#prog").replaceChildren(...N.map((_,k)=>el("i",{class:k<=i?"on":""})));
 view.dir=lang==="ar"?"rtl":"ltr";view.replaceChildren();
 if(!st){view.append(el("div",{class:"card"},el("p",{},t("blocked"))));return}
 const s=T[lang],cap=st.capabilities||{},chan=cap.channels||{};let card;
 if(i===0)card=[el("h1",{},t("pairT")),el("p",{},t("pairD")),field(t("code"),"text","code","one-time-code"),
  el("button",{class:"btn",disabled:busy,on:{click:()=>{const v=$("#code").value.trim();if(/^\d{6}$/.test(v))run("pairing",{code:v});else{note={k:"er",t:t("pairD")};render()}}}},t("next"))];
 else if(i===1)card=[el("h1",{},t("devT")),el("p",{},t("devD")),el("button",{class:"btn",disabled:busy,on:{click:()=>run("device")}},t("check"))];
 else if(i===2)card=[el("h1",{},t("appT")),el("p",{},t("appD")),field(t("id"),"email","aid","username"),field(t("pw"),"password","apw","current-password"),
  need2fa?field(t("c2"),"text","a2","one-time-code"):null,
  el("button",{class:"btn",disabled:busy,on:{click:()=>{const b={apple_id:$("#aid").value.trim(),password:$("#apw").value};if(need2fa)b.code=$("#a2").value.trim();$("#apw").value="";run("apple",b,()=>{need2fa=false})}}},t("next"))];
 else if(i===3){const apps=(cap.apps||[]).length?cap.apps:[{id:"mirsa",name:"Mirsa",available:true}];
  card=[el("h1",{},t("dlT")),el("p",{},t("dlD")),
  ...apps.map(a=>el("button",{class:"opt","aria-pressed":sel.app===a.id,disabled:!a.available,on:{click:()=>{sel.app=a.id;render()}}},a.name,a.available?null:el("small",{},t("unavail")))),
  el("button",{class:"opt","aria-pressed":sel.channel==="stable",on:{click:()=>{sel.channel="stable";render()}}},t("stable")),
  el("button",{class:"opt","aria-pressed":sel.channel==="nightly",disabled:!chan.nightly,on:{click:()=>{sel.channel="nightly";render()}}},t("nightly"),chan.nightly?null:el("small",{},t("unavail"))),
  el("button",{class:"opt","aria-pressed":sel.app==="custom",disabled:!cap.custom_ipa,on:{click:()=>{sel.app="custom";render()}}},t("custom"),cap.custom_ipa?null:el("small",{},t("unavail"))),
  sel.app==="custom"?field(t("url"),"url","cu"):null,
  el("button",{class:"btn",disabled:busy,on:{click:()=>{const b={app:sel.app,channel:sel.channel};if(sel.app==="custom")b.url=$("#cu").value.trim();run("download",b)}}},t("dl"))]}
 else if(i===4)card=[el("h1",{},t("signT")),el("p",{},t("signD")),el("button",{class:"btn",disabled:busy,on:{click:()=>run("sign")}},t("sign"))];
 else card=[el("h1",{},t("inT")),el("p",{},t("inD")),el("button",{class:"btn",disabled:busy,on:{click:()=>run("install",{},()=>{note={k:"ok",t:t("done")}})}},t("inst"))];
 view.append(el("div",{class:"card"},card,msg()));
 if(busy){const b=el("div",{class:"bar"},el("b"));view.append(b)}}
$("#back").onclick=()=>{if(i>0){i--;note=null;render()}};
$("#lang").onclick=()=>{lang=lang==="ar"?"en":"ar";$("#lang").textContent=lang==="ar"?"EN":"ع";render()};
Api.state().then(s=>{st=s;render()}).catch(()=>{st=null;render()});
render();