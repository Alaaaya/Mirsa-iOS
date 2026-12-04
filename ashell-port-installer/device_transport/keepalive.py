"""Background keepalive for a-Shell.

mode "pair": Picture in Picture armed by a USER TAP (shows the PIN).
mode "install": NO browser (the CLI Apple sign-in/2FA prompts must stay
visible): BariStore awake.py silent AVAudioEngine, copied unchanged below
(BariStore, MIT, see LICENSE.BariStore). Local Network permission is the
parent's local_network.py, called before start().

Adapted from BariStore's device-proven PiP approach (baristore/page.html,
awake.py). A bounded loopback HTTP server serves ONE self-contained page for
a-Shell's internal browser. The user taps once: requestPictureInPicture() is
asked BEFORE video.play() (iOS only allows it inside the gesture). While the
page reports PiP on, is_active() is true. The PiP window shows the pairing PIN
and a short status. No audio, no external content, no telemetry.

Honest limits: this cannot query iOS settings (Local Network) and gives no
survival guarantee; it only reports what the page last said. Failing closed:
unsupported/denied PiP or no tap in time raises KeepaliveError.

API (Python 3.9, stdlib only; set_status text is ASCII only):
  with BackgroundSession("pair"|"install", on_line=print) as s:
      s.start(); url = s.launch_url()   # pair only; install has no url; url holds a one-time capability: never log/print it
      s.wait_ready(timeout=120)         # True or raises KeepaliveError
      s.set_pin("123456"); s.set_status("...", progress=0.4)
      s.require_active()                # raises KeepaliveError if PiP not live
  s.close() is idempotent. BackgroundError.user_message = safe Arabic.
"""
import ctypes
import hmac
import json
import re
import socket
import socketserver
import secrets
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

MODES = ("pair", "install")
MAX_BODY = 512
MAX_CONNS = 8
BEAT_FRESH = 12.0          # seconds a PiP heartbeat stays valid
CLOSE_JOIN = 3.0
CONN_TOTAL = 8.0          # total lifetime of one accepted socket (slowloris bound)

MSG_TAP = "اضغط الزر مرة وحدة لتفعيل صورة داخل صورة (PiP)، خلي النافذة العائمة مفتوحة، وافتح الإعدادات."
MSG_UNSUPPORTED = "صورة داخل صورة مو متاحة هون. ما رح كمل لأنه بدونها التطبيق ممكن يتوقف بالخلفية."
MSG_DENIED = "رفض النظام صورة داخل صورة. اضغط الزر مرة ثانية أو افتح الصفحة من جديد."
MSG_TIMEOUT = "ما انضغط الزر بالوقت المحدد، توقفت قبل أي شي على الجهاز."
MSG_NOT_ACTIVE = "صورة داخل صورة مو شغالة. وقفت قبل أي إجراء على الجهاز."


class BackgroundError(RuntimeError):
    """Raised fail-closed. .user_message is safe Arabic text for the user."""

    def __init__(self, message):
        RuntimeError.__init__(self, message)
        self.user_message = message


KeepaliveError = BackgroundError
MSG_CLOSED = "الجلسة مسكرة. وقفت قبل أي إجراء على الجهاز."
MSG_STARTED = "الإبقاء بالخلفية شغال من قبل."
MSG_NOT_RUNNING = "الإبقاء بالخلفية مو شغال."
MSG_AUDIO = "ما قدرت أشغل الإبقاء بالخلفية (صوت صامت). وقفت قبل أي إجراء على الجهاز."


def _clean(text, limit):
    text = "".join(ch for ch in str(text) if " " <= ch < "\x7f")
    return text[:limit]


PAGE = r"""<!doctype html>
<html lang="ar" dir="ltr"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>Mirsa</title>
<style nonce="__NONCE__">
:root{color-scheme:dark;--bg:#0d0817;--card:#1a1230;--line:#2c2150;--p:#a78bfa;--p2:#7c3aed;--ok:#7ce3a1;--bad:#ff9a8f}
*{box-sizing:border-box}
body{margin:0;min-height:100vh;display:grid;place-items:center;background:radial-gradient(120% 80% at 50% -10%,#2a1660 0,var(--bg) 60%);color:#f5f1ff;font:16px/1.6 -apple-system,"SF Pro Text",system-ui,sans-serif;padding:max(20px,env(safe-area-inset-top)) 20px}
main{width:min(420px,100%);background:var(--card);border:1px solid var(--line);border-radius:28px;padding:28px 22px;text-align:center;box-shadow:0 30px 80px rgba(60,20,140,.45)}
h1{margin:0 0 6px;font-size:26px;letter-spacing:.2px}
p{margin:6px 0;color:#cfc6ee}
#st{min-height:3.2em;font-weight:600}
button{margin-top:18px;width:100%;padding:16px;border:0;border-radius:18px;font:700 18px inherit;font-family:inherit;color:#fff;background:linear-gradient(135deg,var(--p2),var(--p));box-shadow:0 10px 30px rgba(124,58,237,.5)}
button:active{transform:scale(.98)}button[disabled]{opacity:.5}
.dot{display:inline-block;width:10px;height:10px;border-radius:50%;background:#6b5a9e;margin-inline-end:8px}
.on .dot{background:var(--ok);box-shadow:0 0 12px var(--ok)}.err .dot{background:var(--bad)}
small{display:block;margin-top:16px;color:#8e84b3}
#pipwrap{position:fixed;right:0;bottom:0;width:2px;height:2px;overflow:hidden;opacity:.02;pointer-events:none}
#pipwrap canvas,#pipwrap video{width:2px;height:2px}
</style></head><body>
<main id="m"><h1>مرسى</h1><p>إبقاء الاتصال بالخلفية</p>
<p id="st"><span class="dot"></span><span id="tx"></span></p>
<button id="go" type="button">تفعيل صورة داخل صورة</button>
<small>ما في صوت ولا إنترنت. النافذة الصغيرة بس تعرض الرمز والحالة.</small></main>
<div id="pipwrap"><canvas id="cv" width="640" height="352"></canvas><video id="vid" muted playsinline webkit-playsinline></video></div>
<script nonce="__NONCE__">
(function(){
"use strict";
var AUTH="__AUTH__",TAP="__TAP__",D={pin:"",status:"",progress:-1,state:"waiting",msg:""};
var cv=document.getElementById("cv"),c=cv.getContext("2d"),vid=document.getElementById("vid");
var m=document.getElementById("m"),tx=document.getElementById("tx"),go=document.getElementById("go");
var wanted=false,err="",lost=0,dead=false,timers=[],seq=0,busy=false,queued=false,pipShown=false,cardStarted=Date.now(),rendered="",renderedAt=0;
vid.srcObject=cv.captureStream(8);
function inPip(){return pipShown||vid.webkitPresentationMode==="picture-in-picture"||document.pictureInPictureElement===vid}
function say(t,cls){tx.textContent=t;m.className=cls||""}
function draw(){
 var W=cv.width,H=cv.height;
 var g=c.createLinearGradient(0,0,W,H);g.addColorStop(0,"#2a1660");g.addColorStop(1,"#0d0817");
 c.fillStyle=g;c.fillRect(0,0,W,H);c.textAlign="center";c.direction="ltr";
 c.fillStyle="#a78bfa";c.font="700 28px -apple-system,system-ui,sans-serif";c.fillText("Mirsa",W/2,48);
 c.fillStyle="#fff";
 var active=D.state==="armed"&&inPip()&&!queued;
 var saved=active&&typeof D.saved==="string"&&D.saved.length>0;
 function text(t,y,size,color){c.direction="rtl";c.fillStyle=color||"#fff";c.font="700 "+size+"px -apple-system,system-ui,sans-serif";c.fillText(t,W/2,y,W-64)}
 if(saved){
  text("تم الاقتران ✓",180,58,"#7ce3a1");text("انحفظ الاتصال بأمان",245,28);
  if(rendered!==D.saved){rendered=D.saved;renderedAt=Date.now()}
 }else if(!active){
  rendered="";renderedAt=0;
  text(D.state==="failed"?"توقّف الاتصال":"بانتظار تأكيد الاتصال",180,40);
  text("خلّي النافذة العائمة مفتوحة",245,28,"#e5dcff");
 }else if(D.pin){
  c.direction="ltr";c.font="800 120px ui-monospace,Menlo,monospace";c.fillText(D.pin,W/2,195);
  text("اكتب هالرمز بالإعدادات",265,30,"#e5dcff");
 }else{
  var card=Math.floor((Date.now()-cardStarted)/6500)%3;
  if(card===0){text("طفّي الـ Wi-Fi وشغّله",140,42);text("استنى يرجع يتصل، وتأكد الـ VPN شغّال",205,27);text("مع بيانات الهاتف، فعّل وضع الطيران واطفيه",260,25,"#e5dcff")}
  else if(card===1){text("افتح الإعدادات",125,42);text("الخصوصية والأمان ثم وضع المطوّر",190,32);c.direction="ltr";c.font="700 36px -apple-system,system-ui,sans-serif";c.fillText("Pair with Mirsa",W/2,250)}
  else{text("اضغط Pair with Mirsa",145,40);text("الرمز بيظهر هون بعد الضغط",215,32,"#e5dcff")}
 }

 if(D.progress>=0){c.fillStyle="rgba(255,255,255,.15)";c.fillRect(60,290,W-120,12);
  c.fillStyle="#7ce3a1";c.fillRect(60,290,(W-120)*Math.min(1,D.progress),12)}
}
function cleanup(){
 if(dead)return;dead=true;wanted=false;pipShown=false;D={pin:"",status:"",progress:-1,state:"finished",msg:""};
 timers.forEach(clearInterval);
 try{vid.pause()}catch(e){}
 try{if(vid.webkitPresentationMode==="picture-in-picture")vid.webkitSetPresentationMode("inline");else if(document.pictureInPictureElement)document.exitPictureInPicture().catch(function(){})}catch(e){}
 try{var st=vid.srcObject;if(st)st.getTracks().forEach(function(t){t.stop()});vid.srcObject=null}catch(e){}
 c.fillStyle="#0d0817";c.fillRect(0,0,cv.width,cv.height);go.disabled=true;say("خلصت الجلسة. تقدر تسكّر النافذة.","")
}
function beat(){
 if(dead)return;
 if(busy){queued=true;return}busy=true;
 var sent=++seq,x=new XMLHttpRequest();x.open("POST","/beat");
 x.setRequestHeader("X-Auth",AUTH);x.setRequestHeader("Content-Type","application/json");
 x.timeout=4000;
 function done(){busy=false;if(queued&&!dead){queued=false;beat()}}
 function failed(){if(++lost>=2)cleanup();done()}
 x.onerror=x.ontimeout=failed;
 x.onload=function(){if(x.status!==200){failed();return}
  var next;try{next=JSON.parse(x.responseText)}catch(e){failed();return}
  if(!next||typeof next!=="object"||Array.isArray(next)||typeof next.state!=="string"||typeof next.pin!=="string"){failed();return}
  if(next.seq!==sent){failed();return}
  D=next;lost=0;draw();
  if(D.state==="finished"){cleanup();return}
  if(D.state==="failed"){say(D.msg,"err")}
  else if(D.state==="armed"&&inPip()&&!queued){say("صورة داخل صورة شغالة. خلي النافذة العائمة مفتوحة، وافتح الإعدادات.","on")}
  else{say(D.msg||"عم ننتظر تأكيد الاتصال بالجلسة.","")}
  done()};
 x.send(JSON.stringify({seq:sent,pip:inPip(),err:err,rendered:rendered&&Date.now()-renderedAt>=1500?rendered:""}));
}
function enter(){
 err="";wanted=true;
 var supported=!!(vid.webkitSupportsPresentationMode&&vid.webkitSupportsPresentationMode("picture-in-picture"))||!!(document.pictureInPictureEnabled&&vid.requestPictureInPicture);
 if(!supported){err="unsupported";beat();return}
 draw();
 try{
  if(vid.webkitSupportsPresentationMode&&vid.webkitSupportsPresentationMode("picture-in-picture")){vid.webkitSetPresentationMode("picture-in-picture")}
  else{vid.requestPictureInPicture().catch(function(){err="denied";beat()})}
 }catch(e){err="denied";beat();return}
 var p=vid.play();if(p&&p.catch)p.catch(function(){err="denied";beat()});
 beat();
}
go.addEventListener("click",enter);
function keepPlaying(){if(!dead&&wanted&&inPip()&&vid.paused)vid.play().catch(function(){})}
vid.addEventListener("pause",function(){setTimeout(keepPlaying,50)});
document.addEventListener("visibilitychange",keepPlaying);
vid.addEventListener("webkitpresentationmodechanged",function(){pipShown=vid.webkitPresentationMode==="picture-in-picture";beat()});
vid.addEventListener("enterpictureinpicture",function(){pipShown=true;beat()});
vid.addEventListener("leavepictureinpicture",function(){pipShown=false;beat()});
timers.push(setInterval(draw,250),setInterval(beat,2000),setInterval(keepPlaying,1000));draw();beat();
})();
</script></body></html>
"""



# ---- BariStore awake.py (MIT), AVAudioEngine silence, unchanged except 'log' ----
MIX_WITH_OTHERS = 1             # AVAudioSessionCategoryOptionMixWithOthers
NOTIFY_OTHERS = 1               # AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
LOOPS = 1                       # AVAudioPlayerNodeBufferLoops
ID = ctypes.c_void_p

_lock = threading.Lock()
_holders = 0
_done = None


class ObjC:
    """objc_msgSend with the types of each call, in an autorelease pool."""

    def __init__(self):
        self.lib = ctypes.CDLL("/usr/lib/libobjc.A.dylib")
        ctypes.CDLL("/System/Library/Frameworks/AVFoundation.framework/AVFoundation")
        self.lib.objc_getClass.restype = ID
        self.lib.objc_getClass.argtypes = [ctypes.c_char_p]
        self.lib.sel_registerName.restype = ID
        self.lib.sel_registerName.argtypes = [ctypes.c_char_p]
        self.lib.objc_autoreleasePoolPush.restype = ID
        self.lib.objc_autoreleasePoolPop.argtypes = [ID]
        self.send = ctypes.cast(self.lib.objc_msgSend, ID).value

    def cls(self, name):
        c = self.lib.objc_getClass(name.encode())
        if not c:
            raise OSError("no class %s" % name)
        return c

    def call(self, restype, obj, selector, *args):
        """[obj selector…] with `args` as (ctype, value) pairs."""
        f = ctypes.CFUNCTYPE(restype, ID, ID, *(t for t, _ in args))(self.send)
        return f(obj, self.lib.sel_registerName(selector.encode()), *(v for _, v in args))

    def new(self, name):
        return self.call(ID, self.call(ID, self.cls(name), "alloc"), "init")

    def string(self, text):
        return self.call(ID, self.cls("NSString"), "stringWithUTF8String:", (ctypes.c_char_p, text.encode()))

    def pool(self):
        return self.lib.objc_autoreleasePoolPush()

    def drain(self, pool):
        self.lib.objc_autoreleasePoolPop(pool)


class Silence:
    """One AVAudioEngine playing silence; the session's category as it was
    before is set again at the end."""

    def __init__(self):
        o = self.o = ObjC()
        self.category = self.engine = self.player = None
        pool = o.pool()
        try:
            self.session = o.call(ID, o.cls("AVAudioSession"), "sharedInstance")
            self.category = o.call(ID, o.call(ID, self.session, "category"), "retain")
            self.options = o.call(ctypes.c_ulong, self.session, "categoryOptions")
            if not o.call(ctypes.c_bool, self.session, "setCategory:withOptions:error:",
                          (ID, o.string("AVAudioSessionCategoryPlayback")), (ctypes.c_ulong, MIX_WITH_OTHERS),
                          (ID, None)):
                raise OSError("the audio session refused its category")
            o.call(ctypes.c_bool, self.session, "setActive:error:", (ctypes.c_bool, True), (ID, None))
            self.engine, self.player = o.new("AVAudioEngine"), o.new("AVAudioPlayerNode")
            o.call(None, self.engine, "attachNode:", (ID, self.player))
            mixer = o.call(ID, self.engine, "mainMixerNode")
            form = o.call(ID, mixer, "outputFormatForBus:", (ctypes.c_ulong, 0))
            frames = int(o.call(ctypes.c_double, form, "sampleRate")) if form else 0
            if not (self.engine and self.player and frames and o.call(ctypes.c_uint32, form, "channelCount")):
                # AVAudioEngine raises an Objective-C exception on what follows without them: a-Shell would end.
                raise OSError("no audio output")
            o.call(None, self.engine, "connect:to:format:", (ID, self.player), (ID, mixer), (ID, form))
            # A new buffer is zeros: silence.
            buffer = o.call(ID, o.call(ID, o.cls("AVAudioPCMBuffer"), "alloc"), "initWithPCMFormat:frameCapacity:",
                            (ID, form), (ctypes.c_uint32, frames))
            if not buffer:
                raise OSError("no audio buffer")
            o.call(None, buffer, "setFrameLength:", (ctypes.c_uint32, frames))
            o.call(None, self.player, "scheduleBuffer:atTime:options:completionHandler:", (ID, buffer), (ID, None),
                   (ctypes.c_ulong, LOOPS), (ID, None))
            o.call(None, buffer, "release")
            self.check()
        except Exception:
            self.close()
            raise
        finally:
            o.drain(pool)

    def check(self):
        """Plays again if it stopped (another app's sound took the session)."""
        o = self.o
        pool = o.pool()
        try:
            if o.call(ctypes.c_bool, self.engine, "isRunning") and o.call(ctypes.c_bool, self.player, "isPlaying"):
                return
            o.call(ctypes.c_bool, self.session, "setActive:error:", (ctypes.c_bool, True), (ID, None))
            if not o.call(ctypes.c_bool, self.engine, "isRunning") and \
                    not o.call(ctypes.c_bool, self.engine, "startAndReturnError:", (ID, None)):
                # A player node told to play while its engine stops raises an exception: not asked.
                raise OSError("the audio engine did not start")
            o.call(None, self.player, "play")
        finally:
            o.drain(pool)

    def close(self):
        """Stops, and sets the session as it was (a message to nil does
        nothing: this also undoes an engine made halfway)."""
        o = self.o
        pool = o.pool()
        try:
            o.call(None, self.player, "stop")
            o.call(None, self.engine, "stop")
            if self.category:
                o.call(ctypes.c_bool, self.session, "setActive:withOptions:error:", (ctypes.c_bool, False),
                       (ctypes.c_ulong, NOTIFY_OTHERS), (ID, None))
                o.call(ctypes.c_bool, self.session, "setCategory:withOptions:error:", (ID, self.category),
                       (ctypes.c_ulong, self.options), (ID, None))
            for x in (self.player, self.engine, self.category):
                o.call(None, x, "release")
        finally:
            o.drain(pool)



class _AudioBackend:
    """Silent audio thread: start() blocks until the engine runs or fails."""

    def __init__(self, factory=None):
        self._factory = factory or Silence
        self._done = threading.Event()
        self._ready = threading.Event()
        self._error = None
        self._ok_at = None
        self._thread = None

    def start(self, timeout=10.0):
        self._thread = threading.Thread(target=self._run, name="mirsa-awake", daemon=True)
        self._thread.start()
        if not self._ready.wait(timeout) or self._error:
            self.close()
            raise BackgroundError(MSG_AUDIO)

    def _run(self):
        try:
            sil = self._factory()
        except Exception as e:
            self._error = e
            self._ready.set()
            return
        self._ok_at = time.monotonic()
        self._ready.set()
        try:
            while not self._done.wait(2):
                try:
                    sil.check()
                    self._ok_at = time.monotonic()
                except Exception:
                    self._ok_at = None
        finally:
            try:
                sil.close()
            except Exception:
                pass

    def active(self):
        t = self._ok_at
        return not self._done.is_set() and t is not None and time.monotonic() - t <= 6.0

    def close(self):
        self._done.set()
        if self._thread is not None and self._thread is not threading.current_thread():
            self._thread.join(CLOSE_JOIN)


class _Server(socketserver.ThreadingMixIn, HTTPServer):
    allow_reuse_address = False
    daemon_threads = True
    block_on_close = False

    def process_request(self, request, client_address):
        if not self.owner._conn_slots.acquire(blocking=False):
            self.close_request(request)
            return
        timer = threading.Timer(CONN_TOTAL, self.owner._kill_sock, (request,))
        timer.daemon = True
        with self.owner._lock:
            dead = self.owner._closed
            if not dead:
                self.owner._socks[request] = timer
        if dead:
            self.close_request(request)
            return
        timer.start()
        super().process_request(request, client_address)

    def shutdown_request(self, request):
        with self.owner._lock:
            timer = self.owner._socks.pop(request, None)
        if timer is not None:
            timer.cancel()
        try:
            super().shutdown_request(request)
        finally:
            try:
                self.owner._conn_slots.release()
            except ValueError:
                pass


class _Handler(BaseHTTPRequestHandler):
    timeout = 5
    protocol_version = "HTTP/1.0"
    server_version = "Mirsa"
    sys_version = ""

    def log_message(self, *a):          # never log (paths hold the capability)
        pass

    def _send(self, code, body=b"", ctype="text/plain; charset=utf-8", nonce=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        if nonce:
            self.send_header("Content-Security-Policy",
                             "default-src 'none'; script-src 'nonce-%s'; style-src 'nonce-%s'; "
                             "connect-src 'self'; media-src blob: mediastream:; img-src data:; "
                             "base-uri 'none'; form-action 'none'; frame-ancestors 'none'" % (nonce, nonce))
        self.end_headers()
        if self.command != "HEAD" and body:
            self.wfile.write(body)

    def _host_ok(self):
        return self.headers.get("Host") == self.server.owner._host

    def do_GET(self):
        o = self.server.owner
        try:
            if not self._host_ok():
                return self._send(400)
            if self.path == "/k/" + o._cap + "/":
                page = o._take_page()
                if page is None:
                    return self._send(404)
                return self._send(200, page[0].encode("utf-8"), "text/html; charset=utf-8", page[1])
            return self._send(404)
        except OSError:
            pass

    def do_POST(self):
        o = self.server.owner
        try:
            if self.path != "/beat" or not self._host_ok():
                return self._send(404)
            if self.headers.get("Origin") != o._origin:
                return self._send(403)
            if not hmac.compare_digest(self.headers.get("X-Auth", ""), o._auth):
                return self._send(403)
            if self.headers.get("Content-Type", "").split(";")[0].strip() != "application/json":
                return self._send(415)
            try:
                n = int(self.headers.get("Content-Length", "-1"))
            except ValueError:
                n = -1
            if n < 0 or n > MAX_BODY:
                return self._send(413)
            data = json.loads(self.rfile.read(n).decode("utf-8"))
            if not isinstance(data, dict):
                raise ValueError
            seq = data.get("seq")
            if type(seq) is not int or not 0 < seq <= 9007199254740991:
                raise ValueError
            if type(data.get("pip")) is not bool or data.get("err") not in ("", "unsupported", "denied"):
                raise ValueError
            rendered = data.get("rendered", "")
            if type(rendered) is not str or len(rendered) > 64:
                raise ValueError
            o._beat(data["pip"], data["err"], seq, rendered)
            self._send(200, json.dumps(o._public_state()).encode("utf-8"), "application/json")
        except (ValueError, UnicodeDecodeError):
            try:
                self._send(400)
            except OSError:
                pass
        except OSError:
            pass

    do_PUT = do_DELETE = do_PATCH = do_OPTIONS = do_HEAD = lambda self: self._send(405)


class BackgroundSession:
    def __init__(self, mode, on_line=print, beat_fresh=BEAT_FRESH, clock=time.monotonic, audio_factory=None):
        if mode not in MODES:
            raise ValueError("mode must be pair or install")
        self.mode = mode
        self._audio = None
        self._audio_factory = audio_factory
        self._say = on_line or (lambda s: None)
        self._fresh = beat_fresh
        self._clock = clock
        self._lock = threading.Lock()
        self._cond = threading.Condition(self._lock)
        self._server = None
        self._thread = None
        self._closed = False
        self._page_taken = False
        self._pin = ""
        self._status = ""
        self._progress = -1.0
        self._last_seq = 0
        self._last_pip = None
        self._ever_pip = False
        self._failed = ""
        self._finished = False
        self._finish_seen = False
        self._saved = ""
        self._saved_seen = False
        self._socks = {}
        self._conn_slots = threading.BoundedSemaphore(MAX_CONNS)
        self._cap = secrets.token_urlsafe(24)
        self._auth = secrets.token_urlsafe(24)
        self._nonce = secrets.token_urlsafe(12)
        self._host = self._origin = ""

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()
        return False

    # lifecycle
    def start(self):
        with self._lock:
            if self._closed:
                raise BackgroundError(MSG_CLOSED)
            if self._server is not None or self._audio is not None:
                raise BackgroundError(MSG_STARTED)
            if self.mode == "install":
                audio = self._audio = _AudioBackend(self._audio_factory)
            else:
                audio = None
        if audio is not None:
            try:
                audio.start()
            except BackgroundError:
                self.close()
                raise
            self._say("الإبقاء بالخلفية شغال بصوت صامت. لا ضمان مطلق، ابقَ قريب من الشاشة.")
            return self
        with self._lock:
            srv = _Server(("127.0.0.1", 0), _Handler)
            srv.owner = self
            self._server = srv
            port = srv.server_address[1]
            self._host = "127.0.0.1:%d" % port
            self._origin = "http://" + self._host
            self._thread = threading.Thread(target=srv.serve_forever, kwargs={"poll_interval": 0.2},
                                            name="mirsa-keepalive", daemon=True)
            self._thread.start()
        self._say(MSG_TAP)
        return self

    def launch_url(self):
        """One-time capability URL for a-Shell's internal browser. Secret: do not print or log."""
        with self._lock:
            if self._server is None or self._closed:
                raise BackgroundError(MSG_NOT_RUNNING)  # install mode has no page
            return "%s/k/%s/" % (self._origin, self._cap)

    def _take_page(self):
        with self._lock:
            if self._closed or self._page_taken:
                return None
            self._page_taken = True
            html = PAGE.replace("__AUTH__", self._auth).replace("__NONCE__", self._nonce).replace("__TAP__", "")
            return html, self._nonce

    def _beat(self, pip, err, seq, rendered=""):
        with self._cond:
            if self._closed or seq <= self._last_seq:
                return
            self._last_seq = seq
            if err and not self._failed:
                self._failed = MSG_UNSUPPORTED if err == "unsupported" else MSG_DENIED
            if pip and not err:
                self._last_pip = self._clock()
                self._ever_pip = True
                self._failed = ""
            else:
                self._last_pip = None   # PiP closed (e.g. terminal): not live at once, no stale window
            if pip and not err and self._saved and hmac.compare_digest(rendered, self._saved):
                self._saved_seen = True
            self._cond.notify_all()

    def _public_state(self):
        with self._lock:
            if self._finished:
                self._finish_seen = True
            return {"seq": self._last_seq, "saved": self._saved if not self._finished else "", "pin": "" if self._finished or self._saved or not self._active_locked() else self._pin, "status": self._status, "progress": self._progress,
                    "state": "finished" if self._finished else "failed" if self._failed else ("armed" if self._active_locked() else "waiting"),
                    "msg": self._failed or ""}

    def _active_locked(self):
        return (not self._closed and self._last_pip is not None
                and self._clock() - self._last_pip <= self._fresh)

    def is_active(self):
        with self._lock:
            if self._audio is not None:
                return not self._closed and self._audio.active()
            return self._active_locked()

    def wait_ready(self, timeout=120.0):
        if not isinstance(timeout, (int, float)) or timeout <= 0:
            raise ValueError("positive timeout required")
        end = time.monotonic() + timeout
        with self._cond:
            while True:
                if self._closed:
                    raise BackgroundError(MSG_CLOSED)
                if self._audio is not None and self._audio.active():
                    return True
                if self._failed and not self._active_locked():
                    raise KeepaliveError(self._failed)
                if self._audio is None and self._active_locked():
                    return True
                left = end - time.monotonic()
                if left <= 0:
                    raise KeepaliveError(MSG_TIMEOUT)
                self._cond.wait(min(left, 0.25))

    def require_active(self):
        if not self.is_active():
            raise KeepaliveError(MSG_NOT_ACTIVE)
        return True

    # content shown in PiP (no secrets beyond the PIN the user must read)
    def set_pin(self, pin):
        pin = str(pin)
        if not re.fullmatch(r"[0-9]{4,10}", pin):
            raise ValueError("pin must be 4-10 digits")
        with self._lock:
            self._pin = pin

    def clear_pin(self):
        with self._lock:
            self._pin = ""

    def set_status(self, text, progress=None):
        with self._lock:
            self._status = _clean(text, 80)
            if progress is not None:
                self._progress = max(0.0, min(1.0, float(progress)))

    def pairing_saved(self, timeout=6.0):
        """Call only AFTER authenticated pair() returns with the record saved.

        Wait boundedly for an authenticated ordered heartbeat acknowledging
        that the canvas drew success. A throttled/closed page may never ack;
        that does not undo the saved pairing or authorize another attempt.
        """
        with self._cond:
            self._pin = ""
            self._saved = secrets.token_urlsafe(24)
            self._saved_seen = False
            end = time.monotonic() + max(0.0, min(float(timeout), 10.0))
            while not self._closed and not self._saved_seen:
                left = end - time.monotonic()
                if left <= 0:
                    return False
                self._cond.wait(min(left, 0.25))
            return self._saved_seen

    def finish(self, grace=2.5):
        """Clears the PIN, tells the page to stop its timers, video and PiP,
        waits up to grace seconds for the page to see it, then closes."""
        try:
            with self._lock:
                if self._closed:
                    return
                self._finished = True
                self._pin = ""
                self._last_pip = None
            if self._server is not None:
                end = time.monotonic() + max(0.0, min(float(grace), 10.0))
                while time.monotonic() < end and not self._finish_seen:
                    time.sleep(0.05)
        finally:
            self.close()

    def _kill_sock(self, sock):
        with self._lock:
            timer = self._socks.pop(sock, None)
        if timer is not None:
            timer.cancel()
        for fn in (lambda: sock.shutdown(socket.SHUT_RDWR), sock.close):
            try:
                fn()
            except Exception:
                pass

    def close(self):
        try:
            self._close()
        except Exception:
            pass

    def _close(self):
        with self._lock:
            if self._closed:
                return
            self._closed = True
            srv, th, audio = self._server, self._thread, self._audio
            self._pin = ""
            self._cond.notify_all()
        if audio is not None:
            audio.close()
        if srv is not None:
            with self._lock:
                socks = list(self._socks)
            for sock in socks:
                self._kill_sock(sock)
            stopper = threading.Thread(target=srv.shutdown, daemon=True)
            stopper.start()
            stopper.join(CLOSE_JOIN)         # bounded: handlers run in their own threads
            try:
                srv.server_close()
            except Exception:
                pass
            with self._lock:
                socks = list(self._socks)
            for sock in socks:
                self._kill_sock(sock)
        if th is not None and th is not threading.current_thread():
            th.join(CLOSE_JOIN)
