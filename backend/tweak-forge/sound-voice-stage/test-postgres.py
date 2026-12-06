"""Real isolated PostgreSQL concurrency/lifecycle test, no network/provider/live DB."""
from concurrent.futures import ThreadPoolExecutor
import json, os
from pathlib import Path
import shutil, socket, subprocess, tempfile, uuid
ROOT=Path(__file__).resolve().parent
BIN=Path(os.environ.get("PG_BIN","/usr/lib/postgresql/16/bin"))
def run(*args,**kw):
    try: return subprocess.check_output(args,text=True,stderr=subprocess.STDOUT,**kw)
    except subprocess.CalledProcessError as e:
        print(e.output)
        raise
with tempfile.TemporaryDirectory(prefix="mirsa-sound-pg-") as tmp:
    tmp=Path(tmp)
    sock=socket.socket();sock.bind(("",0));port=str(sock.getsockname()[1]);sock.close()
    run(str(BIN/"initdb"),"-D",str(tmp/"db"),"-A","trust","-E","UTF8")
    run(str(BIN/"pg_ctl"),"-D",str(tmp/"db"),"-o",f"-k {tmp} -p {port} -c listen_addresses=''","-l",str(tmp/"log"),"start")
    def sql(s=None,path=None):
        cmd=["psql","-h",str(tmp),"-p",port,"-d","postgres","-v","ON_ERROR_STOP=1","-At"]
        return run(*cmd,*(["-f",str(path)] if path else ["-c",s])).strip()
    def obj(s):return json.loads(sql(s) or "null")
    def uid():return str(uuid.uuid4())
    def literal(s):return "'"+s.replace("'","''")+"'"
    def owner():
        u,d=uid(),uid()
        sql(f"insert into auth.users values ('{u}');insert into mirsa_forge_fix_devices values('{u}','{d}');insert into mirsa_forge_devices values('{u}','{d}');")
        return u,d
    def reserve(u,d,i=None,text="مرحبا",target=60000):
        i=i or uid()
        return obj(f"select mirsa_sound_voice_reserve('{u}','{d}','{i}',{literal(text)},{target},'m4a')")
    def owned(u,d,i,cancel=False):
        return obj(f"select mirsa_sound_voice_owned('{u}','{d}','{i}',{str(cancel).lower()})")
    try:
        for name in ["fixtures/bootstrap.sql","fixtures/canonical-chat-send.sql","fixtures/canonical-silent-hold.sql","fixtures/canonical-silent-send.sql","fixtures/canonical-bot-voice.sql","schema.sql"]:
            sql(path=ROOT/name)
        u,d=owner()
        with ThreadPoolExecutor(max_workers=12) as pool:
            rows=list(pool.map(lambda _:reserve(u,d),range(12)))
        assert sum("row" in r for r in rows)==2,rows
        assert sql(f"select count(*) from mirsa_chat_messages where user_id='{u}' and role='user'")=="2"
        assert sql(f"select count(*) from mirsa_reply_gate_escalations where user_id='{u}'")=="2"
        print("PASS actual atomic active quota race, canonical originals and silent-review hold")
        u,d=owner();i=uid()
        with ThreadPoolExecutor(max_workers=12) as pool:
            rows=list(pool.map(lambda _:reserve(u,d,i),range(12)))
        assert len({r["row"]["thread_id"] for r in rows})==1
        assert sum(not r["replayed"] for r in rows)==1
        assert reserve(u,d,i,"different")["error"]=="conflict"
        other,otherd=owner()
        assert reserve(other,otherd,i)["error"]=="conflict"
        assert owned(other,otherd,i) is None
        assert owned(u,otherd,i) is None
        print("PASS concurrent idempotency and owner/device isolation")
        for _ in range(9):
            owned(u,d,i,True);i=reserve(u,d)["row"]["id"]
        owned(u,d,i,True)
        assert reserve(u,d)["error"]=="rate_limit"
        print("PASS hourly quota counts cancelled jobs")
        u,d=owner();j=reserve(u,d)["row"];i=j["id"];tid=j["thread_id"];lease=uid()
        def claim(lease):return obj(f"select mirsa_sound_voice_claim('{tid}','{i}','{lease}')")
        assert claim(lease)["status"]=="generating"
        assert claim(uid())["error"]=="leased"
        sql(f"update mirsa_sound_voice_jobs set lease_until=clock_timestamp()-interval '1 second' where id='{i}'")
        lease=uid();assert claim(lease)["lease"]==lease
        print("PASS durable lease recovery rejects competing/stale workers")
        # Full actual canonical bot voice commit is inside the sound lifecycle transaction.
        aid=uid()
        data={"id":aid,"threadID":tid,"requestMessageID":i,"requestedByUser":True,
              "requestEvidence":"typed owned sound request","reviewedText":j["text"],"contextSHA256":"a"*64,
              "stateToken":"fixture-state","voice":"Charon","provider":"edge","durationMS":900,
              "sha256":"b"*64,"size":1024}
        payload=literal(json.dumps(data,ensure_ascii=False))
        def commit(finish,nonce=lease,p=payload):
            return obj(f"select mirsa_sound_voice_commit('{i}','{nonce}',{p}::jsonb,repeat('c',64),{str(finish).lower()})")
        assert commit(False,uid())["error"]=="not_pending"
        too_long={**data,"durationMS":60001}
        assert commit(False,p=literal(json.dumps(too_long)))["error"]=="scope"
        assert commit(False)["item"]["status"]=="pending"
        assert owned(u,d,i)["status"]=="generating"
        assert commit(True)["item"]["status"]=="ready"
        assert owned(u,d,i)["status"]=="ready"
        projection=obj(f"select mirsa_bot_voice_answer_projection('{tid}','{u}','{d}')")
        assert projection["answers"][0]["requestMessageID"]==i
        assert sql(f"select count(*) from mirsa_chat_messages where auto_parent='{i}' and role='kat'")=="1"
        assert commit(True)["ready"] is True
        assert commit(True,uid())["error"]=="conflict"
        print("PASS canonical private speech reservation, atomic ready commit and historical answer projection")
        owned(u,d,i,True)
        assert owned(u,d,i)["status"]=="cancelled"
        assert commit(True)["error"]=="not_pending"
        print("PASS cancellation fences finalization even after ready")
        u,d=owner();j=reserve(u,d)["row"];i=j["id"];tid=j["thread_id"];lease=uid()
        assert claim(lease)["status"]=="generating"
        owned(u,d,i,True)
        assert claim(lease)["error"]=="not_pending"
        sql(f"update mirsa_sound_voice_jobs set expires_at=clock_timestamp()-interval '1 second' where id='{i}'")
        assert owned(u,d,i)["status"]=="expired"
        print("PASS cancellation/expiry before generation and result retrieval")
        # Simulate a lost wake and real DB restart. Canonical queued original remains discoverable.
        u,d=owner();j=reserve(u,d)["row"]
        run(str(BIN/"pg_ctl"),"-D",str(tmp/"db"),"-m","fast","restart","-o",f"-k {tmp} -p {port} -c listen_addresses=''","-l",str(tmp/"log"))
        assert owned(u,d,j["id"])["status"]=="queued"
        assert sql(f"select count(*) from mirsa_reply_gate_escalations where message_id='{j['request_id']}'")=="1"
        stage=tmp/"canonical"
        shutil.copytree(Path(os.environ.get("MIRSA_CANONICAL_REFERENCE","/home/kit/mirsa-review-direct-stage22/stages291-verified")),stage)
        for name in ("sound-voice-adapters.mjs","test-adapters.mjs"):
            shutil.copy2(ROOT/name,stage/name)
        shutil.copy2(ROOT.parent/"signing-sound-online-voice.mjs",stage/"signing-sound-online-voice.mjs")
        run("patch","-p1","--fuzz=0","-i",str(ROOT/"canonical.patch"),cwd=stage)
        audio=tmp/"fixture.m4a"
        run("ffmpeg","-nostdin","-v","error","-f","lavfi","-i","sine=frequency=440:duration=1","-c:a","aac","-y",str(audio))
        env={**os.environ,"PGHOST":str(tmp),"PGPORT":port,"SOUND_AUDIO_FIXTURE":str(audio)}
        deno=os.environ.get("DENO","/home/kit/ar32-tools/node_modules/deno/deno")
        print(run(deno,"check","--cached-only","index.ts",cwd=stage,env=env).strip())
        print(run(deno,"run","--cached-only","--allow-run=/usr/bin/psql","--allow-env","--allow-read="+str(tmp),"test-adapters.mjs",cwd=stage,env=env).strip())
        # No PUBLIC or ordinary client ACLs on new lifecycle table or RPCs.
        assert sql("select has_table_privilege('authenticated','mirsa_sound_voice_jobs','SELECT')")=="f"
        assert sql("select has_function_privilege('authenticated','mirsa_sound_voice_owned(uuid,uuid,uuid,boolean)','EXECUTE')")=="f"
        print("PASS actual database restart, lost-wake queue recovery and service-only ACL")
    finally:
        run(str(BIN/"pg_ctl"),"-D",str(tmp/"db"),"-m","immediate","stop")
