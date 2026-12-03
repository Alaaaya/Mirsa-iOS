"""Offline presentation and accepted-only request regressions."""
import asyncio
import io
import json
import plistlib
import unittest
from unittest.mock import patch
from prompt_toolkit.input.defaults import create_pipe_input
from prompt_toolkit.output.vt100 import Vt100_Output
from prompt_toolkit.data_structures import Size
from prompt_toolkit.output.color_depth import ColorDepth
from mirsa_tui import Prompt, choice_form, code_form, rtl
from mirsa_ashell import net
from mirsa_ashell.errors import BoundaryError
import test_sms
from test_sms import SMSFake
import run

OPTIONS=(("ابعتلي إشعار",""),("ابعتلي SMS","2"),("عندي رمز","1"))

class Buttons(unittest.TestCase):
    def interact(self, kind, steps, cancel=False):
        text=io.StringIO();dimensions=[27,72];shots=[]
        output=Vt100_Output(text,lambda:Size(*dimensions),term='xterm-256color',default_color_depth=ColorDepth.DEPTH_24_BIT,enable_cpr=False)
        with create_pipe_input() as pipe:
            form=(choice_form(Prompt('اختار طريقة التحقق',kind='choice',options=OPTIONS),input=pipe,output=output)
                  if kind=='choice' else code_form(Prompt('تم الطلب، استنى الإشعار…',sms_fallback=True),input=pipe,output=output))
            async def send():
                await asyncio.sleep(.05)
                for step in steps:
                    if isinstance(step,tuple):dimensions[:]=step;form.app._on_resize()
                    else:pipe.send_text(step)
                    await asyncio.sleep(.06)
                    screen=form.app.renderer.last_rendered_screen
                    if screen:shots.append('\n'.join(''.join(row[x].char for x in range(dimensions[1])) for _,row in sorted(screen.data_buffer.items())))
                if not form.app.is_done:form.app.exit(exception=AssertionError('unfinished'))
            form.app.pre_run_callables.append(lambda:form.app.create_background_task(send()))
            if cancel:
                with self.assertRaises(KeyboardInterrupt):form.run()
                result=None
            else:result=form.run()
            self.assertTrue(all(not b.text and not b._undo_stack for b in form.buffers))
        raw=text.getvalue();self.assertIn('\x1b[?1049l',raw)
        return result,raw,shots

    def test_all_three_buttons_select_without_numeric_entry(self):
        for keys,expected in [(['\r'],''),(['\t','\r'],'2'),(['\x1b[B','\x1b[B','\r'],'1'),(['\x1b[Z','\r'],'1')]:
            result,raw,shots=self.interact('choice',keys);self.assertEqual(result,expected)
            self.assertTrue(any(rtl('ابعتلي SMS') in shot for shot in shots) or keys==['\r'])
            self.assertNotIn('1)',raw);self.assertNotIn('2)',raw)

    def test_code_requires_six_ascii_digits_and_masks_every_redraw(self):
        result,raw,shots=self.interact('code',['12345','\t','\r','\x1b[A','6',(12,25),'\t',(27,72),'\r'])
        self.assertEqual(result,('123456',));self.assertNotIn('12345',raw)
        self.assertTrue(any('*****' in shot for shot in shots))

    def test_sms_fallback_is_button_not_code(self):
        result,raw,_=self.interact('code',['123','\t','\t','\r']);self.assertEqual(result,'2');self.assertNotIn('123',raw)

    def test_cancel_and_escape(self):
        self.interact('choice',['\x03'],cancel=True)
        self.interact('code',['987654','\x1b'],cancel=True)

    def test_arabic_shaping_preserves_latin_code_and_sms_direction(self):
        self.assertIn('SMS',rtl('ابعتلي SMS'));self.assertEqual(rtl('123456'),'123456')
        self.assertNotEqual(rtl('عندي رمز'),'عندي رمز')

    def test_backend_passes_structured_choices_and_no_numeric_instructions(self):
        f=SMSFake(['needs_device_2fa','logged_in']);seen=[]
        def answer(prompt):
            seen.append(prompt);return '1' if prompt.kind=='choice' else '123456'
        with patch.object(run,'password_prompt',side_effect=answer):run.login_once(f,'synthetic')
        self.assertEqual(seen[0].options,OPTIONS);self.assertEqual(seen[1].kind,'code')
        self.assertEqual((f.sends,f.verifies),(0,1))

    def test_accepted_status_never_appears_after_failed_push(self):
        f=SMSFake(['needs_device_2fa']);out=io.StringIO()
        with patch.object(run,'password_prompt',return_value=''),patch.object(f,'send_trusted_device_2fa',side_effect=BoundaryError('synthetic')),patch('sys.stdout',out):
            with self.assertRaises(BoundaryError):run.login_once(f,'synthetic')
        self.assertNotIn('تم الطلب',out.getvalue());self.assertEqual(f.calls,1)

class PushAcceptance(unittest.TestCase):
    def account(self):return test_sms.Tests().account()
    def test_http_200_error_bodies_never_report_accepted_or_leak(self):
        for blob in [b'<html><body><alert><message>SECRET</message></alert></body></html>',b'<ui><error>SECRET</error></ui>',plistlib.dumps({'ec':-22406,'em':'SECRET'}),json.dumps({'serviceErrors':[{'code':'-22406','message':'SECRET'}]}).encode(),b'<broken',b'<!DOCTYPE x [<!ENTITY a "SECRET">]><ui>&a;</ui>']:
            with patch.object(net,'request',return_value=blob) as wire,self.assertRaises(BoundaryError) as raised:self.account().send_trusted_device_2fa()
            wire.assert_called_once();self.assertNotIn('SECRET',net.error_summary(raised.exception))

    def test_pinview_and_identified_ui_alert_not_misclassified(self):
        for blob in [b'<ui><pinView/><alert title="code input"/></ui>',b'<ui><alert id="instruction" title="code input"/></ui>']:
            with patch.object(net,'request',return_value=blob) as wire:
                self.assertEqual(self.account().send_trusted_device_2fa().kind,'needs_device_2fa_verification')
            wire.assert_called_once()

    def test_only_http_200_accepted_and_request_once(self):
        for status in [200,201,204,206,302]:
            blob=net.ResponseBytes(b'<html><body/></html>');blob.http_status=status
            with patch.object(net,'request',return_value=blob) as wire:
                if status==200:self.assertEqual(self.account().send_trusted_device_2fa().kind,'needs_device_2fa_verification')
                else:
                    with self.assertRaises(BoundaryError):self.account().send_trusted_device_2fa()
            wire.assert_called_once()

if __name__=='__main__':unittest.main()
