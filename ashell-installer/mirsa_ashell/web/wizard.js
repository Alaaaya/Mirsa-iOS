"use strict";
const T={ar:{title:"مرسى من جهازك",version:"الإصدار",
 intro:"مثبّت مرسى الكامل — كمّل الخطوات بالترتيب: الاقتران، التنزيل، دخول Apple ID، التجهيز، التوقيع، التثبيت.",
 blocked:"المثبّت المحلي مو متصل أو الجلسة انتهت. سكّر الصفحة وافتحها من أمر mirsa داخل a-Shell.",
 reconnecting:"جارٍ إعادة الاتصال بالسيرفر المحلي…",
 steps:["الاقتران","الجهاز","حساب Apple","التنزيل","التوقيع","التثبيت"],handoffTitle:"تسليم Setup",
 done:"تم",waiting:"بانتظار",running:"جارٍ…",failed:"فشل",
 pairDone:"تم الاقتران — ملف pairing.plist موجود.",
 pairTodo:"لسا ما اقترنت. من a-Shell نفّذ: mirsa pair --pairing-port <البورت> --pairing-file ~/.mirsa-installer/pairing.plist",
 hostLabel:"عنوان الجهاز",portLabel:"بورت الاقتران",fetchUdid:"جيب UDID من الجهاز",udidLabel:"UDID",
 download:"نزّل Mirsa وتحقق من بصمته",downloading:"جارٍ التنزيل والتحقق…",
 checked:"تم التحقق من التنزيل وهوية Mirsa. التطبيق لسه مو موقّع أو مثبّت.",
 stable:"الإصدار المستقر فقط",
 emailLabel:"Apple ID (الإيميل)",passwordLabel:"كلمة سر آبل",serverLabel:"سيرفر anisette",
 consentLabel:"أوافق على إرسال بيانات الدخول لسيرفر anisette للتحقق من الجهاز",
 loginBtn:"سجّل دخول آبل",codeLabel:"رمز التحقق (6 أرقام)",verifyBtn:"تحقق من الرمز",
 resendBtn:"أعد إرسال الرمز",sendDeviceBtn:"أرسل الرمز لجهاز موثوق",
 chooseNumber:"اختار الرقم يلي بدك يوصلك الرمز عليه",sendSmsBtn:"أرسل الرمز برسالة",
 abortBtn:"إلغاء تسجيل الدخول",loggedIn:"مسجّل دخول باسم",needCode:"وصل الرمز؟ اكتبو هون:",
 loginRunning:"جارٍ تسجيل الدخول…",
 bundleLabel:"Bundle ID",deviceNameLabel:"اسم الجهاز",
 provisionBtn:"جهّز الشهادة والبروفايلات",
 revokeTitle:"وصلت للحد الأقصى للشهادات — اختار شو تلغي وكمّل",
 revokeBtn:"ألغِ المحدد وكمّل التجهيز",
 teamLabel:"الفريق",certLabel:"الشهادة",profilesLabel:"البروفايلات",
 approveLabel:"أوافق على تضمين كلمة سر آبل والمفتاح الخاص جوا ملف مرسى الموقّع (نسخة خاصة مؤقتة بتنمسح بعد التثبيت)",
 signBtn:"وقّع مرسى",signing:"جارٍ التوقيع…",signedAs:"تم التوقيع باسم",
 installBtn:"ثبّت مرسى على الجهاز",installing:"جارٍ التثبيت…",installedAs:"تم التثبيت باسم",
 handoffWait:"بيتم التسليم مع التثبيت — مرسى بيستورد بيانات الدخول بأول تشغيل.",
 handoffDone:"تم التسليم — افتح مرسى وبيستورد بيانات الدخول لحالو.",
 checklist:"قبل تجربة المسار الكامل",checks:["فعّل وضع المطور","وصّل LocalDevVPN وأنت على Wi-Fi","اسمح بالوصول للشبكة المحلية","خلّي a-Shell مفتوح"],
 next:"بالمرة الجاية اكتب mirsa داخل a-Shell.",
 pip:"Picture in Picture مو مدعوم بهالنسخة. الصفحة ما بتضمن تشغيل a-Shell بالخلفية.",err:"فشل الطلب المحلي",retry:"إعادة الاتصال"},
 en:{title:"Mirsa, from your device",version:"Version",
 intro:"The complete Mirsa installer — follow the steps in order: pairing, download, Apple ID login, provisioning, signing, install.",
 blocked:"Local installer unavailable or session expired. Close this page and reopen with mirsa in a-Shell.",
 reconnecting:"Reconnecting to the local server…",
 steps:["Pairing","Device","Apple ID","Download","Sign","Install"],handoffTitle:"Setup handoff",
 done:"Done",waiting:"Waiting",running:"Working…",failed:"Failed",
 pairDone:"Paired — pairing.plist is present.",
 pairTodo:"Not paired yet. From a-Shell run: mirsa pair --pairing-port <port> --pairing-file ~/.mirsa-installer/pairing.plist",
 hostLabel:"Device address",portLabel:"Pairing port",fetchUdid:"Fetch UDID from device",udidLabel:"UDID",
 download:"Download Mirsa and verify its digest",downloading:"Downloading and checking…",
 checked:"Download and Mirsa identity verified. The app is not signed or installed yet.",
 stable:"Stable release only",
 emailLabel:"Apple ID (email)",passwordLabel:"Apple password",serverLabel:"Anisette server",
 consentLabel:"I agree to send the login to the anisette server for device verification",
 loginBtn:"Sign in with Apple ID",codeLabel:"Verification code (6 digits)",verifyBtn:"Verify code",
 resendBtn:"Resend code",sendDeviceBtn:"Send code to a trusted device",
 chooseNumber:"Choose the number to receive the code",sendSmsBtn:"Send code by SMS",
 abortBtn:"Cancel Apple login",loggedIn:"Signed in as",needCode:"Got the code? Enter it here:",
 loginRunning:"Signing in…",
 bundleLabel:"Bundle ID",deviceNameLabel:"Device name",
 provisionBtn:"Provision certificate and profiles",
 revokeTitle:"Certificate limit reached — choose what to revoke and continue",
 revokeBtn:"Revoke selected and continue provisioning",
 teamLabel:"Team",certLabel:"Certificate",profilesLabel:"Profiles",
 approveLabel:"I agree to embed the Apple password and private key inside the signed Mirsa IPA (a private temporary copy, deleted after install)",
 signBtn:"Sign Mirsa",signing:"Signing…",signedAs:"Signed as",
 installBtn:"Install Mirsa on the device",installing:"Installing…",installedAs:"Installed as",
 handoffWait:"Handoff rides with the install — Mirsa imports the login on first launch.",
 handoffDone:"Handoff delivered — open Mirsa and it imports the login by itself.",
 checklist:"Before testing the complete path",checks:["Enable Developer Mode","Connect LocalDevVPN on Wi-Fi","Allow Local Network access","Keep a-Shell open"],
 next:"Next time, just type mirsa in a-Shell.",
 pip:"Picture in Picture is unavailable in this build. This page does not keep a-Shell running in the background.",err:"Local request failed",retry:"Reconnect"}};
let lang="ar",state=null,busy={},notes={},reconnecting=false;
const names=["pairing","device","apple","download","sign","install"];
/* Page-only memory (never persisted): the Apple password (login -> sign),
   the anisette server, the device host/port, the logged-in name. */
let appleEmail="",applePassword="",appleServer="https://ani.sidestore.io",appleConsent=false,appleName="",smsNumberId=null,code="";
let host="127.0.0.1",pairingPort="",udid="",bundle="com.alaa.mirsa",deviceName="iPhone";
let signPassword="",signApprove=false,revokeSerials=new Set();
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
function stepDone(k){return !!(state&&state.steps&&state.steps[k]==="done")}
function msg(kind,text){return el("p",{class:"msg "+kind,role:"status"},text)}
function noteLine(step){return notes[step]?msg(notes[step].ok?"ok":"er",notes[step].text):null}
function field(label,type,value,oninput,attrs){
 return el("div",{},el("label",{},label),
  el("input",Object.assign({type:type,value:value,autocomplete:"off",on:{oninput:e=>oninput(e.target.value)}},attrs||{})));
}
function pairingCard(){
 const paired=stepDone("pairing");
 const card=el("div",{class:"card"},el("h2",{},t("steps")[0]+" · "+t("steps")[1]),
  paired?msg("ok",t("pairDone")):el("p",{},t("pairTodo")));
 card.append(field(t("hostLabel"),"text",host,v=>{host=v}));
 card.append(field(t("portLabel"),"text",pairingPort,v=>{pairingPort=v},{inputmode:"numeric"}));
 card.append(el("p",{},t("udidLabel")+": ",el("span",{dir:"ltr"},state.device_udid||udid||"—")));
 card.append(el("button",{class:"btn sec",disabled:!paired||busy.device||!pairingPort,on:{onclick:doDevice}},
  busy.device?t("running"):t("fetchUdid")));
 card.append(noteLine("device"));
 return card;
}
function downloadCard(){
 const st=state.download_status;
 const card=el("div",{class:"card"},el("h2",{},t("steps")[3]+" · "+(st==="done"?t("done"):st==="failed"?t("failed"):st==="downloading"?t("running"):t("waiting"))));
 if(st==="done")card.append(msg("ok",t("checked")));
 if(st==="failed")card.append(msg("er",t("err")));
 card.append(el("button",{class:"btn",disabled:busy.download||st==="downloading"||!state.capabilities.steps.download,on:{onclick:doDownload}},
  st==="downloading"?t("downloading"):t("download")));
 card.append(el("small",{},t("stable")));
 card.append(noteLine("download"));
 return card;
}
function appleCard(){
 const a=state.apple||{kind:"idle"},kind=a.kind;
 const card=el("div",{class:"card"},el("h2",{},t("steps")[2]+" · "+(kind==="logged_in"?t("done"):kind==="idle"?t("waiting"):t("running"))));
 if(kind==="logged_in"){
  card.append(msg("ok",t("loggedIn")+" "+(appleName||"")));
  card.append(el("button",{class:"btn sec",disabled:busy.apple,on:{onclick:()=>apple("abort")}},t("abortBtn")));
 }else if(kind==="idle"){
  card.append(field(t("emailLabel"),"email",appleEmail,v=>{appleEmail=v},{autocapitalize:"off"}));
  card.append(field(t("passwordLabel"),"password",applePassword,v=>{applePassword=v}));
  card.append(field(t("serverLabel"),"url",appleServer,v=>{appleServer=v},{autocapitalize:"off"}));
  card.append(el("label",{},el("input",{type:"checkbox",checked:appleConsent,on:{onchange:e=>{appleConsent=e.target.checked;render()}}})," "+t("consentLabel")));
  card.append(el("button",{class:"btn",disabled:busy.apple||!appleEmail||!applePassword||!appleServer||!appleConsent,
   on:{onclick:()=>{signPassword=applePassword;apple("start",{email:appleEmail,password:applePassword,server:appleServer,consent:"موافق"})}}},
   busy.apple?t("loginRunning"):t("loginBtn")));
 }else if(kind==="needs_device_2fa"){
  card.append(el("p",{},t("sendDeviceBtn")));
  card.append(el("button",{class:"btn",disabled:busy.apple,on:{onclick:()=>apple("devices")}},t("sendDeviceBtn")));
  card.append(el("button",{class:"btn sec",disabled:busy.apple,on:{onclick:()=>apple("abort")}},t("abortBtn")));
 }else if(kind==="needs_sms_2fa"){
  card.append(el("p",{},t("chooseNumber")));
  (a.numbers||[]).forEach(n=>card.append(el("button",{class:"opt","aria-pressed":smsNumberId===n.id,
   on:{onclick:()=>{smsNumberId=n.id;render()}}},n.numberWithDialCode+" ·•"+n.lastTwoDigits)));
  card.append(el("button",{class:"btn",disabled:busy.apple||smsNumberId===null,
   on:{onclick:()=>apple("sms",{id:smsNumberId})}},t("sendSmsBtn")));
  card.append(el("button",{class:"btn sec",disabled:busy.apple,on:{onclick:()=>apple("abort")}},t("abortBtn")));
 }else if(kind==="needs_device_2fa_verification"||kind==="needs_sms_2fa_verification"){
  card.append(el("p",{},t("needCode")));
  card.append(field(t("codeLabel"),"text",code,v=>{code=v},{inputmode:"numeric",maxlength:"6"}));
  card.append(el("button",{class:"btn",disabled:busy.apple||code.length<6,on:{onclick:()=>apple("code",{code:code})}},t("verifyBtn")));
  card.append(el("button",{class:"btn sec",disabled:busy.apple,on:{onclick:()=>apple("resend")}},t("resendBtn")));
  card.append(el("button",{class:"btn sec",disabled:busy.apple,on:{onclick:()=>apple("abort")}},t("abortBtn")));
 }else{
  card.append(el("p",{},a.message||kind));
  card.append(el("button",{class:"btn sec",disabled:busy.apple,on:{onclick:()=>apple("abort")}},t("abortBtn")));
 }
 card.append(noteLine("apple"));
 return card;
}
function provisionCard(){
 const p=state.provision;
 const card=el("div",{class:"card"},el("h2",{},t("provisionBtn")+" · "+(p?t("done"):t("waiting"))));
 card.append(field(t("udidLabel"),"text",udid||state.device_udid||state.provision_udid||"",v=>{udid=v},{autocapitalize:"off"}));
 card.append(field(t("bundleLabel"),"text",bundle,v=>{bundle=v},{autocapitalize:"off"}));
 card.append(field(t("deviceNameLabel"),"text",deviceName,v=>{deviceName=v}));
 if(p){
  card.append(msg("ok",t("teamLabel")+": "+p.team.name+" ("+p.team.teamId+") · "+t("certLabel")+": "+p.certificateId));
  (p.profiles||[]).forEach(pr=>card.append(el("p",{},pr.identifier+" · "+pr.name)));
 }
 if(state.provision_certs){
  card.append(el("p",{class:"msg er",role:"status"},t("revokeTitle")));
  state.provision_certs.forEach(c=>{
   card.append(el("label",{},el("input",{type:"checkbox",checked:revokeSerials.has(c.serialNumber),
    on:{onchange:e=>{if(e.target.checked)revokeSerials.add(c.serialNumber);else revokeSerials.delete(c.serialNumber)}}}),
    " "+(c.machineName||"")+" · "+c.certificateId+" · "+c.serialNumber));
  });
  card.append(el("button",{class:"btn",disabled:busy.provision||revokeSerials.size===0,
   on:{onclick:()=>doProvision([...revokeSerials])}},t("revokeBtn")));
 }
 card.append(el("button",{class:"btn",disabled:busy.provision||!stepDone("apple")||!(udid||state.device_udid||state.provision_udid)||!bundle,
  on:{onclick:()=>doProvision([])}},busy.provision?t("running"):t("provisionBtn")));
 card.append(noteLine("provision"));
 return card;
}
function signCard(){
 const st=state.sign_status;
 const card=el("div",{class:"card"},el("h2",{},t("steps")[4]+" · "+(st==="done"?t("done"):st==="failed"?t("failed"):st==="signing"?t("running"):t("waiting"))));
 if(state.sign_result)card.append(msg("ok",t("signedAs")+" "+state.sign_result.bundle_id));
 if(st==="failed")card.append(msg("er",t("err")));
 card.append(field(t("passwordLabel"),"password",signPassword||applePassword,v=>{signPassword=v}));
 card.append(el("label",{},el("input",{type:"checkbox",checked:signApprove,on:{onchange:e=>{signApprove=e.target.checked;render()}}})," "+t("approveLabel")));
 card.append(el("button",{class:"btn",disabled:busy.sign||st==="signing"||!signApprove||!(signPassword||applePassword)||!stepDone("download")||!stepDone("apple")||!state.provision,
  on:{onclick:doSign}},st==="signing"?t("signing"):t("signBtn")));
 card.append(noteLine("sign"));
 return card;
}
function installCard(){
 const st=state.install_status;
 const card=el("div",{class:"card"},el("h2",{},t("steps")[5]+" · "+(st==="done"?t("done"):st==="failed"?t("failed"):st==="installing"?t("running"):t("waiting"))));
 if(state.install_result)card.append(msg("ok",t("installedAs")+" "+state.install_result.bundle_id+" · "+(state.install_result.status||"")));
 if(st==="failed")card.append(msg("er",t("err")));
 card.append(el("p",{},t("hostLabel")+": "+host+" · "+t("portLabel")+": "+(pairingPort||"—")));
 card.append(el("button",{class:"btn",disabled:busy.install||st==="installing"||!stepDone("sign")||!pairingPort,
  on:{onclick:doInstall}},st==="installing"?t("installing"):t("installBtn")));
 card.append(noteLine("install"));
 return card;
}
function handoffCard(){
 const done=state.install_status==="done";
 const card=el("div",{class:"card"},el("h2",{},t("handoffTitle")+" · "+(done?t("done"):t("waiting"))));
 card.append(done?msg("ok",t("handoffDone")):el("p",{},t("handoffWait")));
 return card;
}
function render(){
 document.documentElement.lang=lang;view.dir=lang==="ar"?"rtl":"ltr";
 $("#lang").textContent=lang==="ar"?"EN":"ع";$("#back").hidden=true;
 $("#prog").replaceChildren(...names.map(k=>el("i",{class:stepDone(k)?"on":""})));
 view.replaceChildren();
 if(!state){view.append(el("div",{class:"card",role:"alert"},el("h1",{},t("title")),
  el("p",{},reconnecting?t("reconnecting"):t("blocked")),
  el("button",{class:"btn",disabled:reconnecting,on:{onclick:reconnect}},t("retry"))));return;}
 view.append(el("div",{class:"card"},el("small",{},t("version")+" ",el("span",{dir:"ltr"},state.version+buildLine(state))),
  el("h1",{},t("title")),el("p",{},t("intro"))));
 view.append(pairingCard());
 view.append(downloadCard());
 view.append(appleCard());
 view.append(provisionCard());
 view.append(signCard());
 view.append(installCard());
 view.append(handoffCard());
 view.append(el("div",{class:"card"},el("h2",{},t("checklist")),T[lang].checks.map(c=>el("p",{},c)),
  el("p",{},t("next")),el("small",{},t("pip"))));
}
async function load(){try{state=await Api.state()}catch(_){state=null}render()}
async function reconnect(){
 // Retry /api/state every second until the server answers (it may have
 // been suspended by iOS and just resumed), then render the page.
 if(reconnecting)return;reconnecting=true;render();
 try{state=await Api.reconnect(60);notes={}}
 catch(_){state=null}
 reconnecting=false;render();
 resumePolling();
}
async function pollField(field){
 // The action runs on the server; poll /api/state until it finishes, so
 // a suspended page resumes the state instead of losing it. No render
 // while polling, so typed form values are not wiped.
 while(true){
  await new Promise(r=>setTimeout(r,1000));
  try{state=await Api.state()}catch(_){state=null;render();return}
  const v=state[field];
  if(v==="done"||v==="failed")return;
 }
}
function resumePolling(){
 if(!state)return;
 if(state.download_status==="downloading")pollField("download_status").then(load);
 else if(state.sign_status==="signing")pollField("sign_status").then(load);
 else if(state.install_status==="installing")pollField("install_status").then(load);
}
function errText(e){return (e&&(lang==="ar"?e.message_ar:e.message))||t("err")}
async function doDownload(){if(busy.download||!state||!state.capabilities.steps.download)return;
 busy.download=true;notes.download=null;render();
 try{await Api.step("download",{app:"mirsa",channel:"stable"});await pollField("download_status");await load()}
 catch(e){notes.download={ok:false,text:errText(e)}}
 busy.download=false;render();
}
async function doDevice(){if(busy.device)return;
 busy.device=true;notes.device=null;render();
 try{const r=await Api.step("device",{host:host,pairing_port:parseInt(pairingPort,10)});
  if(r&&r.udid)udid=r.udid;await load()}
 catch(e){notes.device={ok:false,text:errText(e)}}
 busy.device=false;render();
}
async function apple(action,extra){if(busy.apple)return;
 busy.apple=true;notes.apple=null;render();
 try{const r=await Api.step("apple",Object.assign({action:action},extra||{}));
  if(r&&r.name)appleName=r.name.first+" "+r.name.last;
  code="";await load()}
 catch(e){notes.apple={ok:false,text:errText(e)}}
 busy.apple=false;render();
}
async function doProvision(revoke){if(busy.provision)return;
 busy.provision=true;notes.provision=null;render();
 try{await Api.step("provision",{udid:udid||state.device_udid||state.provision_udid,bundle:bundle,
  device_name:deviceName,extensions_behavior:"reuse_main",extension_suffixes:[".liveactivity"],revoke:revoke||[]});
  revokeSerials=new Set();await load()}
 catch(e){await load();notes.provision={ok:false,text:errText(e)}}
 busy.provision=false;render();
}
async function doSign(){if(busy.sign)return;
 busy.sign=true;notes.sign=null;render();
 try{await Api.step("sign",{password:signPassword||applePassword,approve:true});
  await pollField("sign_status");await load()}
 catch(e){notes.sign={ok:false,text:errText(e)}}
 busy.sign=false;render();
}
async function doInstall(){if(busy.install)return;
 busy.install=true;notes.install=null;render();
 try{await Api.step("install",{approve:true,host:host,pairing_port:parseInt(pairingPort,10)});
  await pollField("install_status");await load()}
 catch(e){notes.install={ok:false,text:errText(e)}}
 busy.install=false;render();
}
$("#lang").onclick=()=>{lang=lang==="ar"?"en":"ar";notes={};render()};
/* iOS suspends a-Shell in the background. When the page comes back,
   reconnect automatically (every second until the server answers) or,
   if already connected, refresh once so an action that finished while
   away shows up. */
function onReturn(){if(document.hidden)return;if(!state)reconnect();else load().then(resumePolling)}
if(typeof document!=="undefined"){document.addEventListener("visibilitychange",onReturn)}
if(typeof window!=="undefined"){window.addEventListener("focus",onReturn)}
load().then(resumePolling);
