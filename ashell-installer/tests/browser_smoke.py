"""Optional real Chromium + real loopback server integration, synthetic IPA only."""
import hashlib
import json
from pathlib import Path
import tempfile
import threading
from unittest.mock import patch
from playwright.sync_api import sync_playwright
from mirsa_ashell.api import Session, make_server
from mirsa_ashell.source import select
from test_core import catalog, make_ipa

with tempfile.TemporaryDirectory() as d:
    session=Session(d);server=make_server(session)
    worker=threading.Thread(target=server.serve_forever,daemon=True);worker.start()
    url="http://127.0.0.1:"+str(server.server_port)
    fake=Path(d)/"synthetic.ipa";make_ipa(fake)
    release=select(catalog(size=fake.stat().st_size,sha256=hashlib.sha256(fake.read_bytes()).hexdigest()))
    try:
        with sync_playwright() as p:
            browser=p.chromium.launch(headless=True,args=["--no-sandbox"])
            context=browser.new_context(viewport={"width":390,"height":844})
            page=context.new_page();errors=[];requests=[]
            page.on("pageerror",lambda e:errors.append(str(e)))
            page.on("request",lambda r:requests.append(r.url))
            page.goto(url+"/#token="+session.token)
            page.get_by_role("heading",name="ميرسا من جهازك").wait_for()
            assert page.url==url+"/", "Session fragment was not removed"
            assert page.locator('input[type="email"]').count()==1, "Apple login email input missing"
            assert page.locator('input[type="password"]').count()>=1, "Apple login password input missing"
            assert page.evaluate("localStorage.length + sessionStorage.length")==2, "Session token not stored for reconnect"
            assert page.evaluate("document.documentElement.scrollWidth<=innerWidth"), "Mobile horizontal overflow"
            assert page.locator("#back").is_hidden()
            with patch("mirsa_ashell.api.public_json",return_value=catalog()),patch("mirsa_ashell.api.select",return_value=release),patch("mirsa_ashell.api.download",return_value=fake):
                page.get_by_role("button",name="نزّل Mirsa وتحقق من بصمته").click()
                page.get_by_text("تم التحقق من التنزيل وهوية Mirsa. التطبيق لسه مو موقّع أو مثبّت.",exact=True).wait_for()
            page.get_by_role("button",name="وقّع مرسى").wait_for()
            page.get_by_role("button",name="ثبّت مرسى على الجهاز").wait_for()
            page.locator("#lang").click()
            page.get_by_role("heading",name="Mirsa, from your device",exact=True).wait_for()
            page.get_by_text("The complete Mirsa installer",exact=False).wait_for()
            assert page.locator("input").count()>0
            assert page.evaluate("document.documentElement.lang")=="en"
            assert page.locator("#view").get_attribute("dir")=="ltr"
            assert all(r.startswith(url+"/") for r in requests), "Unexpected external browser request"
            assert not errors, errors
            assert session.download_info["bundle"]=="com.alaa.mirsa"
            print(json.dumps({"chromium":browser.version,"mobile_width":390,"token_removed":True,"token_stored":True,"live_login_inputs":True,"real_backend_synthetic_download":True,"ar_en":True,"page_errors":errors}))
            context.close();browser.close()
    finally:
        server.shutdown();server.server_close();worker.join()
