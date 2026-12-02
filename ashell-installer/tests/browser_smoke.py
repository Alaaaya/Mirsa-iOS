"""Optional real Chromium + real loopback server integration, synthetic IPA only.

Covers the one-button wizard: main screen (Apple ID, password, one
consent, Install), calm-luxe progress card, Advanced sheet, and the
standing rule that the literal word "null" never appears on the page.
Runs in CI (Playwright); not installed on the dev host.
"""
import hashlib
import json
from pathlib import Path
import tempfile
import threading
from unittest.mock import patch
from playwright.sync_api import sync_playwright
from mirsa_ashell.api import Session, make_server
from mirsa_ashell.errors import BoundaryError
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
            page.locator(".hero h2").wait_for()
            assert page.url==url+"/", "Session fragment was not removed"
            # Main screen: exactly one Apple ID field, one password field,
            # one consent checkbox, one Install button. No technical
            # fields, no second password field on the main screen.
            assert page.locator('input[type="email"]').count()==1, "Apple login email input missing"
            assert page.locator('input[type="password"]').count()==1, "exactly one password field expected"
            assert page.locator('input[type="checkbox"]').count()==1, "exactly one consent expected"
            install=page.get_by_role("button",name="ثبّت مرسى")
            assert install.is_disabled(), "Install must wait for email + password + consent"
            assert page.evaluate("localStorage.length + sessionStorage.length")==2, "Session token not stored for reconnect"
            assert page.evaluate("document.documentElement.scrollWidth<=innerWidth"), "Mobile horizontal overflow"
            assert "null" not in page.locator("body").inner_text(), "literal null on the main screen"
            # Progress card starts at 0% with the six real stages.
            assert page.locator("#pct").inner_text()=="0%"
            assert "التنزيل" in page.locator("#stageLabels").inner_text()
            # Advanced sheet: details + log + UDID + technical fields.
            page.get_by_role("button",name="⚙").click()
            page.get_by_text("متقدم",exact=True).wait_for()
            page.get_by_role("button",name="جيب UDID").wait_for()
            assert page.locator(".sheet input").count()>=4, "technical fields missing from Advanced"
            page.get_by_role("button",name="إغلاق").click()
            # One-button run: download is mocked, Apple login is stubbed
            # to fail fast (no real Apple network in the smoke test).
            def _apple_fails(session, body):
                raise BoundaryError("Apple login failed")
            with patch("mirsa_ashell.api.public_json",return_value=catalog()),patch("mirsa_ashell.api.select",return_value=release),patch("mirsa_ashell.api.download",return_value=fake),patch("mirsa_ashell.api._apple_action",side_effect=_apple_fails):
                page.locator('input[type="email"]').fill("test@example.com")
                page.locator('input[type="password"]').fill("SYNTHETIC_SECRET")
                page.locator('input[type="checkbox"]').check()
                install.click()
                page.wait_for_function("document.querySelector('.msg.er') !== null",timeout=30000)
            assert session.download_info["bundle"]=="com.alaa.mirsa"
            assert "null" not in page.locator("body").inner_text(), "literal null after a failed run"
            page.get_by_role("button",name="EN").click()
            page.get_by_role("heading",name="Mirsa",exact=True).first.wait_for()
            assert page.evaluate("document.documentElement.lang")=="en"
            assert page.locator("#view").get_attribute("dir")=="ltr"
            assert all(r.startswith(url+"/") for r in requests), "Unexpected external browser request"
            assert not errors, errors
            print(json.dumps({"chromium":browser.version,"mobile_width":390,"token_removed":True,"token_stored":True,"one_button":True,"no_null":True,"ar_en":True,"page_errors":errors}))
            context.close();browser.close()
    finally:
        server.shutdown();server.server_close();worker.join()
