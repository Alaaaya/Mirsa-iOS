"use strict";
/* One-button Mirsa installer (calm-luxe). Main screen: Apple ID, password,
   one consent, Install. Everything after that runs itself in order
   (download -> Apple login -> 2FA modal if needed -> certificate -> sign
   -> install -> Setup) with a real progress bar from /api/state.
   Pairing is automatic (saved port, then mDNS); UDID + device name fill
   themselves; the bundle id is fixed. Technical fields live under
   Advanced. No value is ever rendered as the literal word "null". */
const LOGO="data:image/jpeg;base64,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";
const T={ar:{title:"مرسى",sub:"مثبّت مرسى من جهازك — زر واحد وكلشي بيمشي لحالو.",
 version:"الإصدار",tunnel:"النفق",vpn:"LocalDevVPN",apple:"حساب Apple",device:"الجهاز",
 connected:"متصل",disconnected:"مو متصل",running:"شغّال",stopped:"واقف",
 notLoggedIn:"مو مسجّل دخول",loggedInAs:"مسجّل دخول باسم",unknownDevice:"جهاز مو معروف",
 emailLabel:"Apple ID (الإيميل)",passwordLabel:"كلمة سر آبل",
 consentLabel:"أوافق على تضمين كلمة سر آبل والمفتاح الخاص جوا ملف مرسى الموقّع (نسخة خاصة مؤقتة بتنمسح بعد التثبيت)",
 installBtn:"ثبّت مرسى",installing:"جارٍ التثبيت…",installedDone:"تم التثبيت — افتح مرسى وبيستورد بيانات الدخول لحالو.",
 stages:{download:"التنزيل",apple:"دخول Apple",provision:"الشهادة",sign:"التوقيع",install:"التثبيت",setup:"Setup"},
 stageOf:"المرحلة",of:"من",needCode:"وصل الرمز؟ اكتبو هون:",codeLabel:"رمز التحقق (6 أرقام)",
 verifyBtn:"تحقق من الرمز",resendBtn:"أعد إرسال الرمز",sendDeviceBtn:"أرسل الرمز لجهاز موثوق",
 chooseNumber:"اختار الرقم يلي بدك يوصلك الرمز عليه",sendSmsBtn:"أرسل الرمز برسالة",
 cancelBtn:"إلغاء",revokeTitle:"وصلت للحد الأقصى للشهادات — اختار شو تلغي وكمّل",
 revokeBtn:"ألغِ المحدد وكمّل التجهيز",advTitle:"متقدم",detailsTitle:"التفاصيل",logTitle:"السجل",
 getUdid:"جيب UDID",udidCopied:"تم نسخ UDID",hostLabel:"عنوان الجهاز",portLabel:"بورت الاقتران",
 bundleLabel:"Bundle ID",serverLabel:"سيرفر anisette",deviceNameLabel:"اسم الجهاز",
 advNote:"فاضي = تلقائي. هالحقول بتتجاوز الاكتشاف التلقائي بس.",
 resetAdv:"إعادة تعيين",closeBtn:"إغلاق",err:"فشل الطلب المحلي",retryBtn:"إعادة المحاولة",
 tunnelDown:"النفق مو متصل — تأكد أنو LocalDevVPN شغال وأنو الجهاز مقترن.",
 blocked:"المثبّت المحلي مو متصل أو الجلسة انتهت. سكّر الصفحة وافتحها من أمر mirsa داخل a-Shell.",
 reconnecting:"جارٍ إعادة الاتصال بالسيرفر المحلي…",pairing:"جارٍ الاتصال بالجهاز…",
 teamLabel:"الفريق",certLabel:"الشهادة",profilesLabel:"البروفايلات"},
 en:{title:"Mirsa",sub:"Install Mirsa from your device — one button, everything runs itself.",
 version:"Version",tunnel:"Tunnel",vpn:"LocalDevVPN",apple:"Apple account",device:"Device",
 connected:"Connected",disconnected:"Disconnected",running:"Running",stopped:"Stopped",
 notLoggedIn:"Not signed in",loggedInAs:"Signed in as",unknownDevice:"Unknown device",
 emailLabel:"Apple ID (email)",passwordLabel:"Apple password",
 consentLabel:"I agree to embed the Apple password and private key inside the signed Mirsa IPA (a private temporary copy, deleted after install)",
 installBtn:"Install Mirsa",installing:"Installing…",installedDone:"Installed — open Mirsa and it imports the login by itself.",
 stages:{download:"Download",apple:"Apple login",provision:"Certificate",sign:"Signing",install:"Install",setup:"Setup"},
 stageOf:"Stage",of:"of",needCode:"Got the code? Enter it here:",codeLabel:"Verification code (6 digits)",
 verifyBtn:"Verify code",resendBtn:"Resend code",sendDeviceBtn:"Send code to a trusted device",
 chooseNumber:"Choose the number to receive the code",sendSmsBtn:"Send code by SMS",
 cancelBtn:"Cancel",revokeTitle:"Certificate limit reached — choose what to revoke and continue",
 revokeBtn:"Revoke selected and continue",advTitle:"Advanced",detailsTitle:"Details",logTitle:"Log",
 getUdid:"Get UDID",udidCopied:"UDID copied",hostLabel:"Device address",portLabel:"Pairing port",
 bundleLabel:"Bundle ID",serverLabel:"Anisette server",deviceNameLabel:"Device name",
 advNote:"Empty = automatic. These fields only override auto-discovery.",
 resetAdv:"Reset",closeBtn:"Close",err:"Local request failed",retryBtn:"Retry",
 tunnelDown:"Tunnel is down — check LocalDevVPN and that the device is paired.",
 blocked:"Local installer unavailable or session expired. Close this page and reopen with mirsa in a-Shell.",
 reconnecting:"Reconnecting to the local server…",pairing:"Connecting to the device…",
 teamLabel:"Team",certLabel:"Certificate",profilesLabel:"Profiles"}};
let lang="ar",state=null,running=false,runError=null,reconnecting=false,pairing=false;
let appleEmail="",applePassword="",appleConsent=false,appleName="";
let advHost="",advPort="",advBundle="",advServer="https://ani.sidestore.io",advDeviceName="";
let revokeSerials=new Set(),modalResolve=null;
const $=s=>document.querySelector(s),view=$("#view");
const t=k=>T[lang][k];
/* Never render null/undefined/empty as a value: fall back to "—". This is
   the rule that keeps the literal word "null" off the screen. */
function txt(v,fb){return (v===null||v===undefined||v==="")?(fb===undefined?"—":fb):String(v)}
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
function errText(e){return (e&&(lang==="ar"?e.message_ar:e.message))||t("err")}
function stageLabel(key){return (T[lang].stages||{})[key]||key}
function deviceLine(){const d=state&&state.device_info;
 if(!d)return t("unknownDevice");
 const model=txt(d.model,"");const ios=txt(d.ios_version,"");
 return (model+(ios?" · iOS "+ios:""))||t("unknownDevice");}
function statusRows(){
 const a=state?state.apple||{kind:"idle"}:{kind:"idle"};
 const rows=[
  {icon:"⇄",cls:"c0",title:t("tunnel"),value:state?(state.tunnel==="connected"?t("connected"):t("disconnected")):"—",
   dot:state?(state.tunnel==="connected"?"ok":"bad"):""},
  {icon:"◈",cls:"c1",title:t("vpn"),value:state?(state.vpn==="running"?t("running"):t("stopped")):"—",
   dot:state?(state.vpn==="running"?"ok":""):""},
  {icon:"◉",cls:"c2",title:t("apple"),value:a.kind==="logged_in"?(t("loggedInAs")+" "+txt(appleName,"")):t("notLoggedIn"),
   dot:a.kind==="logged_in"?"ok":(a.kind==="idle"?"":"run")},
  {icon:"▣",cls:"c3",title:t("device"),value:deviceLine(),
   dot:state&&state.device_udid?"ok":(pairing?"run":"")}];
 return el("div",{class:"card"},rows.map(r=>el("div",{class:"st"},
  el("span",{class:"si "+r.cls},r.icon),
  el("div",{class:"tx"},el("b",{},r.title),el("span",{dir:"ltr"},r.value)),
  el("span",{class:"dot "+r.dot}))));
}
function formCard(){
 const done=state&&state.install_status==="done";
 const card=el("div",{class:"card"});
 if(done){card.append(el("div",{class:"msg ok"},t("installedDone")));return card;}
 card.append(el("div",{class:"field"},el("label",{},t("emailLabel")),
  el("input",{type:"email",value:appleEmail,placeholder:"name@example.com",autocomplete:"off",autocapitalize:"off",
   disabled:running,on:{oninput:e=>{appleEmail=e.target.value;render()}}})));
 card.append(el("div",{class:"field"},el("label",{},t("passwordLabel")),
  el("input",{type:"password",value:applePassword,autocomplete:"off",
   disabled:running,on:{oninput:e=>{applePassword=e.target.value;render()}}})));
 card.append(el("label",{class:"consent"},
  el("input",{type:"checkbox",checked:appleConsent,disabled:running,
   on:{onchange:e=>{appleConsent=e.target.checked;render()}}}),el("span",{},t("consentLabel"))));
 card.append(el("div",{style:"padding:0 16px 12px"},
  el("button",{class:"cta",disabled:running||!appleEmail||!applePassword||!appleConsent,
   on:{onclick:runInstall}},running?t("installing"):t("installBtn"))));
 if(runError)card.append(el("div",{class:"msg er"},runError),
  el("div",{style:"padding:0 16px 12px"},
   el("button",{class:"btn-sec",on:{onclick:runInstall}},t("retryBtn"))));
 return card;
}
function progressCard(){
 const stages=state?state.stages||[]:[];
 const pct=state?state.progress_pct||0:0;
 const idx=state?state.stage_index||0:0;
 const card=el("div",{class:"card prog"});
 card.append(el("div",{class:"row"},
  el("span",{class:"lbl"},t("stageOf")+" "+txt(idx+1,"1")+" "+t("of")+" 6"),
  el("span",{class:"pct",id:"pct"},pct+"%")));
 card.append(el("div",{class:"bar"},el("b",{id:"barFill",style:"width:"+pct+"%"})));
 card.append(el("div",{class:"stages",id:"stageLabels"},stages.map((s,i)=>
  el("span",{class:s.status==="done"?"done":(i===idx?"active":"")},stageLabel(s.key)))));
 if(state&&state.tunnel==="disconnected"&&!state.device_udid)
  card.append(el("div",{class:"msg er"},t("tunnelDown")));
 return card;
}
function render(){
 document.documentElement.lang=lang;view.dir=lang==="ar"?"rtl":"ltr";
 view.replaceChildren();
 const ph=el("div",{class:"ph"});
 ph.append(el("div",{class:"top"},el("h1",{},t("title")),
  el("button",{class:"ib",type:"button",on:{onclick:()=>{lang=lang==="ar"?"en":"ar";render()}}},lang==="ar"?"EN":"ع"),
  el("button",{class:"ib",type:"button",on:{onclick:openAdvanced}}, "⚙")));
 ph.append(el("div",{class:"hero"},
  el("div",{class:"halo"},el("img",{src:LOGO,alt:"Mirsa"})),
  el("h2",{},t("title")),el("p",{},t("sub"))));
 if(!state){
  ph.append(el("div",{class:"card"},el("p",{style:"padding:12px 16px"},
   reconnecting?t("reconnecting"):t("blocked")),
   el("div",{style:"padding:0 16px 12px"},
    el("button",{class:"btn-sec",disabled:reconnecting,on:{onclick:reconnect}},t("retryBtn")))));
  view.append(ph);return;
 }
 ph.append(el("div",{class:"small"},t("version")+" "+txt(state.version,"") + buildLine(state)));
 ph.append(statusRows());
 ph.append(formCard());
 ph.append(progressCard());
 ph.append(el("button",{class:"adv",type:"button",on:{onclick:openAdvanced}},
  el("span",{},t("advTitle")),el("span",{},"›")));
 view.append(ph);
}
/* --- modals (same calm-luxe language) --- */
function openModal(node){
 closeModal();
 const ov=el("div",{class:"overlay"},el("div",{class:"sheet"},node));
 ov.addEventListener("click",e=>{if(e.target===ov&&!running)closeModal()});
 document.body.append(ov);
}
function closeModal(){const ov=document.querySelector(".overlay");if(ov)ov.remove();modalResolve=null;}
function askCode(kind,numbers){
 return new Promise((resolve,reject)=>{
  let code="",numId=null;
  const body=el("div",{});
  const redraw=()=>{
   body.replaceChildren();
   if(kind==="needs_device_2fa"){
    body.append(el("h3",{},t("sendDeviceBtn")),
     el("button",{class:"cta",on:{onclick:async()=>{
       try{const r=await Api.step("apple",{action:"devices"});kind=r.apple.kind;redraw()}
       catch(e){runError=errText(e);closeModal();render();reject(e)}}}},
      t("sendDeviceBtn")));
   }else if(kind==="needs_sms_2fa"){
    body.append(el("h3",{},t("chooseNumber")));
    (numbers||[]).forEach(n=>body.append(el("button",{class:"opt","aria-pressed":numId===n.id,
     on:{onclick:()=>{numId=n.id;redraw()}}},txt(n.numberWithDialCode,"")+" ·•"+txt(n.lastTwoDigits,""))));
    body.append(el("button",{class:"cta",disabled:numId===null,on:{onclick:async()=>{
      try{const r=await Api.step("apple",{action:"sms",id:numId});kind=r.apple.kind;redraw()}
      catch(e){runError=errText(e);closeModal();render();reject(e)}}}},
     t("sendSmsBtn")));
   }else{
    body.append(el("h3",{},t("needCode")),
     el("div",{class:"field"},el("label",{},t("codeLabel")),
      el("input",{type:"text",value:code,inputmode:"numeric",maxlength:"6",autocomplete:"off",
       on:{oninput:e=>{code=e.target.value.replace(/\D/g,"").slice(0,6);redraw()}}})),
     el("div",{class:"row"},
      el("button",{class:"cta",disabled:code.length<6,on:{onclick:()=>{closeModal();resolve(code)}}},t("verifyBtn")),
      el("button",{class:"btn-sec",on:{onclick:async()=>{
       try{await Api.step("apple",{action:"resend"})}
       catch(e){runError=errText(e);closeModal();render();reject(e)}}}},
       t("resendBtn"))));
   }
   body.append(el("button",{class:"btn-sec",on:{onclick:()=>{
     Api.step("apple",{action:"abort"}).catch(()=>{});closeModal();reject(new Error("aborted"))}}},
    t("cancelBtn")));
  };
  redraw();openModal(body);
 });
}
function askRevoke(certs){
 return new Promise((resolve,reject)=>{
  const body=el("div",{});
  const redraw=()=>{
   body.replaceChildren();
   body.append(el("h3",{},t("revokeTitle")));
   (certs||[]).forEach(c=>body.append(el("label",{class:"consent"},
    el("input",{type:"checkbox",checked:revokeSerials.has(c.serialNumber),
     on:{onchange:e=>{if(e.target.checked)revokeSerials.add(c.serialNumber);else revokeSerials.delete(c.serialNumber);redraw()}}}),
    el("span",{},txt(c.machineName,"")+" · "+txt(c.certificateId,"")+" · "+txt(c.serialNumber,"")))));
   body.append(el("div",{class:"row"},
    el("button",{class:"cta",disabled:revokeSerials.size===0,
     on:{onclick:()=>{closeModal();resolve([...revokeSerials])}}},t("revokeBtn")),
    el("button",{class:"btn-sec",on:{onclick:()=>{closeModal();reject(new Error("aborted"))}}},t("cancelBtn"))));
  };
  redraw();openModal(body);
 });
}
function openAdvanced(){
 const body=el("div",{});
 const d=state||{};
 const info=d.device_info||{};
 const redraw=()=>{
  body.replaceChildren();
  body.append(el("h3",{},t("advTitle")));
  body.append(el("div",{},el("h3",{style:"font-size:15px"},t("detailsTitle"))));
  const kv=(k,v)=>el("div",{class:"kv"},el("span",{},k),el("b",{dir:"ltr"},txt(v,"—")));
  body.append(kv(t("version"),txt(d.version,"") + buildLine(d)));
  body.append(kv("UDID",txt(d.device_udid,"—")));
  body.append(kv(t("device"),txt(info.model,"—")+" · iOS "+txt(info.ios_version,"—")));
  body.append(kv(t("tunnel"),txt(d.tunnel,"—")));
  body.append(kv(t("vpn"),txt(d.vpn,"—")));
  body.append(kv(t("hostLabel"),txt(d.device_host,"—")+" : "+txt(d.device_port,"—")));
  body.append(el("div",{class:"row"},
   el("button",{class:"btn-sec",on:{onclick:async()=>{
     try{await Api.step("device",{});await load();redraw()}
     catch(e){runError=errText(e);render()}}}},
    t("getUdid")),
   el("button",{class:"btn-sec",on:{onclick:()=>{
     const u=txt(d.device_udid,"");
     if(navigator.clipboard&&u!=="—")navigator.clipboard.writeText(u).catch(()=>{});
     closeModal();}}},t("udidCopied"))));
  body.append(el("div",{},el("h3",{style:"font-size:15px"},t("logTitle"))));
  Api.logs().then(r=>{const logEl=body.querySelector(".log");
   if(logEl)logEl.textContent=(r.events||[]).map(e=>txt(e.code,"")+" · "+txt(e.time,"")).join("\n")||"—";}).catch(()=>{});
  body.append(el("div",{class:"log"},"—"));
  body.append(el("p",{},t("advNote")));
  const f=(label,value,oninput,attrs)=>el("div",{class:"field"},el("label",{},label),
   el("input",Object.assign({type:"text",value:value,autocomplete:"off",on:{oninput:e=>oninput(e.target.value)}},attrs||{})));
  body.append(f(t("hostLabel"),advHost,v=>{advHost=v},{placeholder:"127.0.0.1"}));
  body.append(f(t("portLabel"),advPort,v=>{advPort=v},{inputmode:"numeric",placeholder:"auto"}));
  body.append(f(t("bundleLabel"),advBundle,v=>{advBundle=v},{placeholder:"com.alaa.mirsa"}));
  body.append(f(t("serverLabel"),advServer,v=>{advServer=v},{placeholder:"https://ani.sidestore.io"}));
  body.append(f(t("deviceNameLabel"),advDeviceName,v=>{advDeviceName=v},{placeholder:"iPhone"}));
  body.append(el("div",{class:"row"},
   el("button",{class:"btn-sec",on:{onclick:()=>{advHost="";advPort="";advBundle="";advServer="https://ani.sidestore.io";advDeviceName="";redraw()}}},t("resetAdv")),
   el("button",{class:"cta",on:{onclick:closeModal}},t("closeBtn"))));
 };
 redraw();openModal(body);
}
/* --- API helpers --- */
async function load(){try{state=await Api.state()}catch(_){state=null}render()}
async function reconnect(){
 if(reconnecting)return;reconnecting=true;render();
 try{state=await Api.reconnect(60)}catch(_){state=null}
 reconnecting=false;render();resumePolling();
}
async function waitFor(fn,timeoutMs){
 const started=Date.now();
 while(true){
  await new Promise(r=>setTimeout(r,1000));
  try{state=await Api.state()}catch(_){state=null;render();throw new Error("unreachable")}
  updateProgress();
  if(fn(state))return state;
  if(Date.now()-started>(timeoutMs||600000))throw new Error("timeout");
 }
}
function updateProgress(){
 if(!state)return;
 const pct=state.progress_pct||0;
 const p=$("#pct"),b=$("#barFill"),s=$("#stageLabels");
 if(p)p.textContent=pct+"%";
 if(b)b.style.width=pct+"%";
 if(s){const idx=state.stage_index||0;
  s.replaceChildren(...(state.stages||[]).map((st,i)=>
   el("span",{class:st.status==="done"?"done":(i===idx?"active":"")},stageLabel(st.key))));}
}
function resumePolling(){
 if(!state)return;
 if(state.download_status==="downloading"||state.sign_status==="signing"||state.install_status==="installing"){
  waitFor(st=>st.download_status!=="downloading"&&st.sign_status!=="signing"&&st.install_status!=="installing").then(load).catch(()=>{});
 }
}
async function ensureDevice(){
 if(state&&state.device_udid)return;
 pairing=true;render();
 try{
  const body={};
  if(advHost)body.host=advHost;
  if(advPort)body.pairing_port=parseInt(advPort,10);
  await Api.step("device",body);await load();
 }finally{pairing=false;}
 if(!state||!state.device_udid)throw new Error("device");
}
async function doDownload(){
 if(state&&state.download_status==="done")return;
 await Api.step("download",{app:"mirsa",channel:"stable"});
 await waitFor(st=>st.download_status==="done"||st.download_status==="failed");
 if(state.download_status!=="done")throw new Error("download");
}
async function doApple(){
 if(state&&state.apple&&state.apple.kind==="logged_in")return;
 const r=await Api.step("apple",{action:"start",email:appleEmail,password:applePassword,
  server:advServer||"https://ani.sidestore.io",consent:"موافق"});
 if(r&&r.name)appleName=r.name.first+" "+r.name.last;
 await load();
 while(state&&state.apple&&state.apple.kind!=="logged_in"){
  const kind=state.apple.kind;
  if(kind==="needs_device_2fa"||kind==="needs_sms_2fa"||kind==="needs_device_2fa_verification"||kind==="needs_sms_2fa_verification"){
   const code=await askCode(kind,state.apple.numbers);
   const r2=await Api.step("apple",{action:"code",code:code});
   if(r2&&r2.name)appleName=r2.name.first+" "+r2.name.last;
   await load();
  }else if(kind==="needs_login"){
   await load();
  }else{
   throw new Error("apple:"+kind);
  }
 }
 if(!state||!state.apple||state.apple.kind!=="logged_in")throw new Error("apple");
}
async function doProvision(){
 if(state&&state.provision)return;
 const udid=state.device_udid||state.provision_udid;
 const name=(state.device_info&&state.device_info.name)||advDeviceName||"iPhone";
 const body={udid:udid,bundle:advBundle||"com.alaa.mirsa",device_name:name,
  extensions_behavior:"reuse_main",extension_suffixes:[".liveactivity"],revoke:[]};
 try{
  await Api.step("provision",body);await load();
 }catch(e){
  if(e&&e.code==="max_certs"&&e.certificates){
   const serials=await askRevoke(e.certificates);
   body.revoke=serials;revokeSerials=new Set();
   await Api.step("provision",body);await load();
  }else throw e;
 }
 if(!state.provision)throw new Error("provision");
}
async function doSign(){
 if(state&&state.sign_status==="done")return;
 await Api.step("sign",{approve:true});
 await waitFor(st=>st.sign_status==="done"||st.sign_status==="failed");
 if(state.sign_status!=="done")throw new Error("sign");
}
async function doInstall(){
 if(state&&state.install_status==="done")return;
 const body={approve:true};
 if(advHost)body.host=advHost;
 if(advPort)body.pairing_port=parseInt(advPort,10);
 await Api.step("install",body);
 await waitFor(st=>st.install_status==="done"||st.install_status==="failed");
 if(state.install_status!=="done")throw new Error("install");
}
async function runInstall(){
 if(running)return;
 if(!appleEmail||!applePassword||!appleConsent)return;
 running=true;runError=null;render();
 try{
  await ensureDevice();
  await doDownload();
  await doApple();
  await doProvision();
  await doSign();
  await doInstall();
  await load();
 }catch(e){
  runError=errText(e);await load();
 }finally{running=false;render();}
}
async function autoPair(){
 if(!state||state.device_udid)return;
 pairing=true;render();
 try{await Api.step("device",{});await load();}
 catch(_){await load();}
 finally{pairing=false;render();}
}
function onReturn(){if(document.hidden)return;if(!state)reconnect();else load().then(resumePolling)}
if(typeof document!=="undefined"){document.addEventListener("visibilitychange",onReturn)}
if(typeof window!=="undefined"){window.addEventListener("focus",onReturn)}
load().then(()=>{resumePolling();autoPair();});
