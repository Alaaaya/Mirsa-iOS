import json, os, sys, threading, time, unittest, urllib.request, urllib.error
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from device_transport import keepalive as K


def req(s, path, method="GET", body=None, headers=None, host=None):
    h = dict(headers or {})
    url = s._origin + path
    r = urllib.request.Request(url, data=body, method=method)
    for k, v in h.items():
        r.add_header(k, v)
    if host:
        r.remove_header("Host"); r.add_header("Host", host)
    try:
        with urllib.request.urlopen(r, timeout=3) as x:
            return x.status, x.read(), x.headers
    except urllib.error.HTTPError as e:
        return e.code, e.read(), e.headers


def beat(s, pip=True, err="", seq=None, **kw):
    h = {"Origin": s._origin, "X-Auth": s._auth, "Content-Type": "application/json"}
    h.update(kw)
    if seq is None:
        seq = s._last_seq + 1
    return req(s, "/beat", "POST", json.dumps({"seq": seq, "pip": pip, "err": err}).encode(), h)


class T(unittest.TestCase):
    def mk(self, **kw):
        s = K.BackgroundSession("pair", on_line=lambda x: self.lines.append(x), **kw)
        self.addCleanup(s.close)
        self.lines = []
        return s

    def test_bind_loopback_and_page_once(self):
        s = self.mk().start()
        self.assertTrue(s._host.startswith("127.0.0.1:"))
        self.assertEqual(s._server.server_address[0], "127.0.0.1")
        code, body, h = req(s, "/k/%s/" % s._cap)
        self.assertEqual(code, 200)
        self.assertIn(b"requestPictureInPicture", body)
        self.assertLess(body.index(b'webkitSetPresentationMode("picture-in-picture")'), body.index(b"vid.play()"))
        self.assertLess(body.index(b"requestPictureInPicture().catch"), body.index(b"vid.play()"))
        self.assertIn("script-src 'nonce-", h["Content-Security-Policy"])
        self.assertNotIn(b"http://", body.replace(b"http://127", b""))
        self.assertEqual(req(s, "/k/%s/" % s._cap)[0], 404)       # one-time

    def test_paths_and_host(self):
        s = self.mk().start()
        self.assertEqual(req(s, "/")[0], 404)
        self.assertEqual(req(s, "/k/wrong/")[0], 404)
        self.assertEqual(req(s, "/k/%s/" % s._cap, host="evil.example")[0], 400)
        self.assertEqual(req(s, "/x", "PUT", b"")[0], 405)

    def test_beat_auth_origin_body(self):
        s = self.mk().start()
        self.assertEqual(beat(s, Origin="http://evil")[0], 403)
        self.assertEqual(beat(s, **{"X-Auth": "bad"})[0], 403)
        self.assertEqual(beat(s, **{"Content-Type": "text/plain"})[0], 415)
        h = {"Origin": s._origin, "X-Auth": s._auth, "Content-Type": "application/json"}
        self.assertEqual(req(s, "/beat", "POST", b"x" * 600, h)[0], 413)
        self.assertEqual(req(s, "/beat", "POST", b"[1]", h)[0], 400)
        self.assertEqual(req(s, "/beat", "POST", b"{bad", h)[0], 400)
        self.assertFalse(s.is_active())

    def test_ready_pin_status_no_secret_in_logs(self):
        s = self.mk().start()
        s.set_pin("123456"); s.set_status("x\x00y" * 100, 5)
        threading.Timer(0.2, lambda: beat(s, True)).start()
        self.assertTrue(s.wait_ready(3))
        code, body, _ = beat(s, True)
        d = json.loads(body)
        self.assertEqual((d["pin"], d["state"], d["progress"]), ("123456", "armed", 1.0))
        self.assertLessEqual(len(d["status"]), 80); self.assertNotIn("\x00", d["status"])
        blob = " ".join(self.lines)
        for secret in (s._cap, s._auth, "123456"):
            self.assertNotIn(secret, blob)
        s.require_active()

    def test_fail_closed(self):
        s = self.mk().start()
        threading.Timer(0.1, lambda: beat(s, False, "unsupported")).start()
        with self.assertRaises(K.KeepaliveError) as c:
            s.wait_ready(3)
        self.assertEqual(str(c.exception), K.MSG_UNSUPPORTED)
        s2 = self.mk().start()
        with self.assertRaises(K.KeepaliveError):
            s2.wait_ready(0.3)
        with self.assertRaises(K.KeepaliveError):
            s2.require_active()

    def test_staleness(self):
        now = [100.0]
        s = self.mk(clock=lambda: now[0]).start()
        beat(s, True); self.assertTrue(s.is_active())
        now[0] += 13; self.assertFalse(s.is_active())
        with self.assertRaises(K.KeepaliveError):
            s.require_active()

    def test_cancel_and_idempotent_close(self):
        s = self.mk().start()
        res = []
        th = threading.Thread(target=lambda: res.append(self._w(s)))
        th.start(); time.sleep(0.2); s.close(); th.join(3)
        self.assertEqual(res, [K.MSG_CLOSED])
        s.close(); s.close()
        self.assertFalse(s._thread.is_alive())
        with self.assertRaises(K.KeepaliveError):
            s.start()
        with self.assertRaises(K.KeepaliveError):
            s.launch_url()

    def _w(self, s):
        try:
            s.wait_ready(10)
        except K.KeepaliveError as e:
            return str(e)

    def test_validation_and_context(self):
        with self.assertRaises(ValueError):
            K.BackgroundSession("x")
        class F:
            def check(self): pass
            def close(self): pass
        with K.BackgroundSession("pair", on_line=None) as s:
            s.start()
            for bad in ("12", "abc123", "1" * 11, "12 34"):
                with self.assertRaises(ValueError):
                    s.set_pin(bad)
        self.assertTrue(s._closed)

    def test_install_audio_mode(self):
        log = []

        class Fake:
            def check(self): log.append("check")
            def close(self): log.append("close")
        s = K.BackgroundSession("install", on_line=None, audio_factory=Fake)
        s.start()
        self.assertTrue(s.wait_ready(1)); s.require_active(); s.set_status("Signing", 0.5)
        self.assertIsNone(s._server)
        with self.assertRaises(K.BackgroundError):
            s.launch_url()
        s.close(); s.close()
        self.assertEqual(log, ["close"])
        self.assertFalse(s.is_active())

    def test_install_audio_fail_closed(self):
        def bad(): raise OSError("no audio output")
        s = K.BackgroundSession("install", on_line=None, audio_factory=bad)
        with self.assertRaises(K.BackgroundError) as c:
            s.start()
        self.assertEqual(c.exception.user_message, K.MSG_AUDIO)
        self.assertTrue(s._closed)
        with self.assertRaises(K.BackgroundError):
            s.require_active()

    def test_ascii_status(self):
        s = self.mk(); s.set_status("ok \u0627\u0644 x")
        self.assertEqual(s._status, "ok  x")

    def test_arabic_text_and_constants(self):
        s = self.mk().start()
        body = req(s, "/k/%s/" % s._cap)[1].decode()
        self.assertIn("خلي النافذة العائمة مفتوحة، وافتح الإعدادات", body)
        self.assertNotIn("ارجع للتطبيق", body)
        self.assertIn("خلي النافذة العائمة مفتوحة، وافتح الإعدادات", K.MSG_TAP)
        self.assertNotIn("ارجع للتطبيق", K.MSG_TAP)
        for needle in ("keepPlaying", "visibilitychange", "setInterval(keepPlaying,1000)", "function cleanup"):
            self.assertIn(needle, body)
        s.close()
        for call in (s.start, s.launch_url):
            with self.assertRaises(K.BackgroundError) as c:
                call()
            self.assertTrue(any(ord(ch) > 127 for ch in c.exception.user_message))
        s2 = self.mk().start()
        with self.assertRaises(K.BackgroundError) as c:
            s2.start()
        self.assertEqual(c.exception.user_message, K.MSG_STARTED)

    def test_pip_closed_revokes_at_once(self):
        s = self.mk().start()
        beat(s, True); self.assertTrue(s.is_active())
        beat(s, False); self.assertFalse(s.is_active())
        with self.assertRaises(K.BackgroundError):
            s.require_active()
        beat(s, True); beat(s, False, "denied")
        self.assertFalse(s.is_active())

    def test_finish_clears_pin_and_tells_page(self):
        s = self.mk().start()
        s.set_pin("4321"); beat(s, True)
        th = threading.Thread(target=lambda: s.finish(3))
        th.start(); time.sleep(0.2)
        d = json.loads(beat(s, True)[1])
        th.join(5)
        self.assertEqual((d["state"], d["pin"]), ("finished", ""))
        self.assertTrue(s._closed); self.assertEqual(s._pin, "")
        s.finish(); s.close()

    def test_page_http_and_malformed_failures_expire_pin(self):
        import shutil, subprocess
        node = shutil.which("node")
        if not node:
            self.skipTest("Node is optional for host-only browser regression")
        function = "function beat(){" + K.PAGE.split("function beat(){", 1)[1].split("function enter(){", 1)[0]
        fixture = """
const vm=require("vm"),assert=require("assert");
const fn=JSON.parse(process.argv[1]);
for(const failure of ["http","json","shape","network"]){
 const c={dead:false,lost:0,D:{pin:"123456"},AUTH:"dummy",rendered:"",renderedAt:0,draw:()=>{},err:"",wanted:false,
          requests:[],seq:0,busy:false,queued:false,inPip:()=>true,say:()=>{}};
 c.cleanup=()=>{c.dead=true;c.D={pin:""}};
 c.XMLHttpRequest=function(){this.open=()=>{};this.setRequestHeader=()=>{};
   this.send=()=>{};c.requests.push(this)};
 vm.createContext(c);vm.runInContext(fn,c);
 for(let i=0;i<2;i++){
  vm.runInContext("beat()",c);const x=c.requests[c.requests.length-1];
  if(failure==="network"){x.onerror()}
  else{x.status=failure==="http"?503:200;x.responseText=failure==="json"?"{":"[]";x.onload()}
  if(i===0)assert.equal(c.dead,false);
 }
 assert.equal(c.dead,true,failure);assert.equal(c.D.pin,"",failure);
}
"""
        result = subprocess.run([node, "-e", fixture, json.dumps(function)],
                                capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr.decode("utf-8", "replace"))

    def test_delayed_old_false_does_not_revoke_new_true(self):
        s = self.mk().start()
        beat(s, True, seq=2)
        self.assertTrue(s.wait_ready(1))
        result = json.loads(beat(s, False, seq=1)[1])
        self.assertEqual((result["seq"], result["state"]), (2, "armed"))
        s.require_active()
        beat(s, False, seq=3)
        self.assertFalse(s.is_active())
        beat(s, True, seq=2)
        self.assertFalse(s.is_active())

    def test_error_cannot_mark_pip_active_and_sequence_is_strict(self):
        s = self.mk().start()
        beat(s, True, "denied", seq=1)
        self.assertFalse(s.is_active())
        for seq in (True, 0, -1, "2", None, 9007199254740992):
            h = {"Origin": s._origin, "X-Auth": s._auth, "Content-Type": "application/json"}
            self.assertEqual(req(s, "/beat", "POST",
                json.dumps({"seq": seq, "pip": True, "err": ""}).encode(), h)[0], 400)
        self.assertFalse(s.is_active())


    def test_duplicate_snapshot_does_not_refresh_expiry(self):
        now = [100.0]
        s = self.mk(clock=lambda: now[0]).start()
        beat(s, True, seq=1)
        now[0] += 13
        beat(s, True, seq=1)
        self.assertFalse(s.is_active())
        beat(s, True, seq=2)
        self.assertTrue(s.is_active())

    def test_page_singleflight_and_authoritative_readiness(self):
        import shutil, subprocess
        node = shutil.which("node")
        if not node:
            self.skipTest("Node host browser regression")
        function = "function beat(){" + K.PAGE.split("function beat(){", 1)[1].split("function enter(){", 1)[0]
        fixture = """
const vm=require("vm"),assert=require("assert"),fn=JSON.parse(process.argv[1]);
function make(){
 const c={dead:false,lost:0,D:{pin:""},AUTH:"dummy",rendered:"",renderedAt:0,draw:()=>{},err:"",wanted:true,
 seq:0,busy:false,queued:false,pip:true,requests:[],says:[],inPip:()=>c.pip,
 say:(text,cls)=>c.says.push(cls||"")};
 c.cleanup=()=>{c.dead=true;c.D={pin:""}};
 c.XMLHttpRequest=function(){this.open=()=>{};this.setRequestHeader=()=>{};
 this.send=(body)=>{this.body=JSON.parse(body)};c.requests.push(this)};
 vm.createContext(c);vm.runInContext(fn,c);
 c.send=()=>vm.runInContext("beat()",c);
 c.ack=(x,state,seq=x.body.seq)=>{x.status=200;x.responseText=JSON.stringify({seq,state,pin:"",msg:""});x.onload()};
 return c;
}
let c=make();c.send();c.send();c.send();
assert.equal(c.requests.length,1);assert.equal(c.queued,true);
c.pip=false;c.ack(c.requests[0],"armed");
assert(!c.says.includes("on"));assert.equal(c.requests.length,2);
assert.equal(c.requests[1].body.pip,false);
c.ack(c.requests[1],"waiting");assert(!c.says.includes("on"));
for(const [state,pip] of [["waiting",true],["armed",false]]){
 c=make();c.pip=pip;c.send();c.ack(c.requests[0],state);
 assert(!c.says.includes("on"));
}
c=make();c.send();c.ack(c.requests[0],"armed");assert(c.says.includes("on"));
c=make();c.send();c.ack(c.requests[0],"armed",0);assert(!c.says.includes("on"));
"""
        result = subprocess.run([node, "-e", fixture, json.dumps(function)], capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr.decode("utf-8", "replace"))

    def test_canvas_instruction_cards_pin_and_saved(self):
        import shutil, subprocess
        node = shutil.which("node")
        if not node:
            self.skipTest("Node host canvas regression")
        draw = "function draw(){" + K.PAGE.split("function draw(){", 1)[1].split("function cleanup(){", 1)[0]
        fixture = r"""
const vm=require('vm'),assert=require('assert'),fn=JSON.parse(process.argv[1]);
let now=0,text=[];
const ctx={createLinearGradient:()=>({addColorStop:()=>{}}),fillRect:()=>{},fillText:t=>text.push(t)};
const x={c:ctx,cv:{width:640,height:352},D:{state:'armed',pin:'',progress:-1},
 queued:false,cardStarted:0,rendered:'',renderedAt:0,Date:{now:()=>now},inPip:()=>true};
vm.createContext(x);vm.runInContext(fn,x);
function draw(){text=[];vm.runInContext('draw()',x);return text.join('|')}
assert(draw().includes('Wi-Fi'));now=6500;assert(draw().includes('الخصوصية والأمان'));
assert(draw().includes('Pair with Mirsa'));now=13000;assert(draw().includes('الرمز بيظهر'));
x.D.pin='123456';assert(draw().includes('123456'));assert(!draw().includes('تم الاقتران'));
x.D.saved='authenticated-nonce';assert(draw().includes('تم الاقتران ✓'));
assert(!draw().includes('123456'));assert.equal(x.rendered,'authenticated-nonce');
for(const state of ['failed','waiting','finished']){x.D.state=state;assert(!draw().includes('123456'));assert(!draw().includes('تم الاقتران'));assert.equal(x.rendered,'')}
"""
        result = subprocess.run([node, "-e", fixture, json.dumps(draw)], capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr.decode("utf-8", "replace"))

    def test_saved_ack_order_auth_and_bounded_wait(self):
        s = self.mk().start(); beat(s, True, seq=1); s.set_pin("123456")
        self.assertEqual(s._public_state()["saved"], "")
        result = []
        worker = threading.Thread(target=lambda: result.append(s.pairing_saved(2)))
        worker.start()
        end = time.monotonic()+1
        while not s._saved and time.monotonic()<end:
            time.sleep(.005)
        state = s._public_state()
        self.assertEqual(state["pin"], "")
        self.assertTrue(state["saved"])
        s._beat(True, "", 1, state["saved"])  # stale cannot ack
        self.assertFalse(s._saved_seen)
        h = {"Origin": s._origin, "X-Auth": "bad", "Content-Type": "application/json"}
        body = json.dumps({"seq":2,"pip":True,"err":"","rendered":state["saved"]}).encode()
        self.assertEqual(req(s, "/beat", "POST", body, h)[0],403)
        self.assertFalse(s._saved_seen)
        h["X-Auth"] = s._auth
        self.assertEqual(req(s, "/beat", "POST", body, h)[0],200)
        worker.join(2); self.assertEqual(result,[True])
        t = time.monotonic(); self.assertFalse(s.pairing_saved(.03))
        self.assertLess(time.monotonic()-t,.5)

    def test_slowloris_bounded(self):
        import socket
        K.CONN_TOTAL = 1.0
        self.addCleanup(setattr, K, "CONN_TOTAL", 8.0)
        s = self.mk().start()
        port = s._server.server_address[1]
        socks = []
        for _ in range(K.MAX_CONNS):
            c = socket.create_connection(("127.0.0.1", port))
            c.sendall(b"GET /k/x/ HTTP/1.0\r\nHost: ")      # never finishes
            socks.append(c)
        time.sleep(0.3)
        # server still answers? slots are full: extra connection is dropped, not blocked
        t0 = time.monotonic()
        # total deadline closes the stalled sockets (drip does not renew it)
        for c in socks:
            c.settimeout(3)
            for _ in range(3):
                try:
                    c.sendall(b"a"); time.sleep(0.2)
                except OSError:
                    break
        time.sleep(1.2)
        self.assertEqual(req(s, "/k/wrong/")[0], 404)       # slots free again
        # close with fresh stalled sockets: bounded
        c2 = socket.create_connection(("127.0.0.1", port)); c2.sendall(b"GET ")
        t1 = time.monotonic(); s.close()
        self.assertLess(time.monotonic() - t1, 4.0)
        self.assertFalse(s._thread.is_alive())
        self.assertEqual(s._socks, {})
        for c in socks + [c2]:
            c.close()

if __name__ == "__main__":
    unittest.main()
