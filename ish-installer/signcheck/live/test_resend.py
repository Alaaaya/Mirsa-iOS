"""Network-sealed same-session resend and safe-switch regressions."""
import io,json,unittest
from unittest.mock import patch
from urllib.error import HTTPError
import run
from mirsa_tui import Prompt,choice_form,code_form
from mirsa_ashell import net
from mirsa_ashell.errors import AppleStatusError,BoundaryError
import test_sms
from test_sms import SMSFake,NUMBERS,encoded,error_body,challenge,http_error

class Resend(unittest.TestCase):
    def setUp(self):
        redirect=patch('sys.stdout',new=io.StringIO());redirect.start();self.addCleanup(redirect.stop)

    def flow(self,answers,confirm,*,cooldown=0,states=None):
        f=SMSFake(states or ['needs_device_2fa','logged_in']);f.numbers=[NUMBERS[0]]
        with patch.object(run,'DELIVERY_COOLDOWN',cooldown),patch.object(run,'password_prompt',side_effect=answers),patch.object(run,'choice_prompt',side_effect=confirm):
            run.login_once(f,'synthetic')
        return f

    def test_push_sms_push_same_context_one_final_verification(self):
        f=self.flow(['','2','push','123456'],['send','','send'])
        self.assertEqual((f.calls,f.sends,f.sms,f.verifies,f.sms_verified),(2,2,[37],1,[]))

    def test_sms_resend_uses_exact_server_id_and_sms_verifier(self):
        f=self.flow(['2','2','123456'],['','send'])
        self.assertEqual((f.calls,f.sends,f.sms,f.sms_verified),(2,0,[37,37],[('123456',37)]))
        self.assertEqual(f.fetches,1)

    def test_switch_sms_push_sms_reuses_selected_server_phone(self):
        f=self.flow(['2','push','2','123456'],['','send','send'])
        self.assertEqual((f.calls,f.sends,f.fetches,f.sms),(2,1,1,[37,37]))
        self.assertEqual(f.sms_verified,[('123456',37)])

    def test_cooldown_does_not_send_fetch_confirm_or_sleep(self):
        f=SMSFake(['needs_device_2fa','logged_in']);seen=[];answers=iter(['','2','push','123456'])
        def prompt(p):seen.append(p);return next(answers)
        with patch.object(run.time,'monotonic',return_value=100),patch.object(run,'password_prompt',side_effect=prompt),patch.object(run,'choice_prompt') as confirm,patch.object(run.time,'sleep',side_effect=AssertionError('no sleeping')):
            run.login_once(f,'synthetic')
        self.assertEqual((f.sends,f.fetches,f.calls),(1,0,2));confirm.assert_not_called()
        self.assertIn('Wait 30s',seen[-1].message)

    def test_shared_four_delivery_cap_across_switches(self):
        f=self.flow(['','2','push','2','push','2','123456'],['send','','send','send'])
        self.assertEqual((f.sends,len(f.sms),f.calls),(2,2,2))
        self.assertEqual(f.sms_verified,[('123456',37)])

    def test_back_default_confirmation_does_not_send(self):
        f=self.flow(['','push','123456'],['back'])
        self.assertEqual((f.sends,f.calls),(1,2))

    def test_cancel_confirmation_leaves_one_attempt_no_verify(self):
        f=SMSFake(['needs_device_2fa'])
        with patch.object(run,'DELIVERY_COOLDOWN',0),patch.object(run,'password_prompt',side_effect=['','push']),patch.object(run,'choice_prompt',side_effect=KeyboardInterrupt()),self.assertRaises(KeyboardInterrupt):
            run.login_once(f,'synthetic')
        self.assertEqual((f.calls,f.sends,f.verifies),(1,1,0))

    def test_wrong_code_after_resend_never_retries(self):
        f=SMSFake(['needs_device_2fa'])
        with patch.object(run,'DELIVERY_COOLDOWN',0),patch.object(run,'password_prompt',side_effect=['','push','123456']),patch.object(run,'choice_prompt',return_value='send'),patch.object(f,'verify_trusted_device_2fa',side_effect=AppleStatusError(-21669)) as verify,self.assertRaises(AppleStatusError):
            run.login_once(f,'synthetic')
        self.assertEqual((f.calls,f.sends),(1,2));verify.assert_called_once_with('123456')

    def test_resend_429_stops_no_code_retry_or_auto_switch(self):
        f=SMSFake(['needs_device_2fa']);orig=f.send_trusted_device_2fa
        def send():
            if f.sends:return (_ for _ in ()).throw(http_error(429,error_body(-22411)))
            return orig()
        with patch.object(run,'DELIVERY_COOLDOWN',0),patch.object(run,'password_prompt',side_effect=['','push']),patch.object(run,'choice_prompt',return_value='send'),patch.object(f,'send_trusted_device_2fa',side_effect=send) as push,self.assertRaises(HTTPError):
            run.login_once(f,'synthetic')
        self.assertEqual((push.call_count,f.calls,f.fetches,f.verifies),(2,1,0,0))

    def test_local_action_cap_no_network_spam(self):
        f=SMSFake(['needs_device_2fa'])
        with patch.object(run.time,'monotonic',return_value=100),patch.object(run,'password_prompt',side_effect=['']+['push']*24),self.assertRaises(BoundaryError):
            run.login_once(f,'synthetic')
        self.assertEqual((f.sends,f.calls,f.verifies),(1,1,0))

    def test_budget_boundary_exact_thirty_seconds(self):
        b=run.DeliveryBudget()
        with patch.object(run.time,'monotonic',return_value=100):self.assertTrue(b.reserve())
        with patch.object(run.time,'monotonic',return_value=129.999):self.assertFalse(b.reserve());self.assertEqual(b.count,1)
        with patch.object(run.time,'monotonic',return_value=130):self.assertTrue(b.reserve());self.assertEqual(b.count,2)

    def test_public_phone_response_aliases_preserve_ids(self):
        for field,entry in [('phoneNumbers',[{'id':82,'lastTwoDigits':'44'}]),('phoneNumber',{'id':82,'lastTwoDigits':'44'}),('trustedPhoneNumber',{'id':82,'lastTwoDigits':'44'})]:
            a=test_sms.Tests().account()
            with patch.object(net,'request',return_value=encoded({field:entry})):
                self.assertEqual(a.get_trusted_numbers(),[NUMBERS[1]])

    def test_all_production_tui_presentation_is_ascii_and_not_reshaped(self):
        import mirsa_tui
        captured=[]
        class Stub:
            def __init__(self,*args,**kwargs):captured.append((args,kwargs))
            def run(self):return ('fixture','secret')
        with patch.object(mirsa_tui,'Form',Stub):
            mirsa_tui.sign_in()
            mirsa_tui.choice_form(Prompt('Choose method',kind='choice',options=(('Send push',''),('Send SMS','2'))))
            mirsa_tui.code_form(Prompt('Code requested',options=(('Resend SMS','2'),)))
        def texts(value):
            if isinstance(value,str):yield value
            elif isinstance(value,(list,tuple)):
                for item in value:yield from texts(item)
            elif isinstance(value,dict):
                for item in value.values():yield from texts(item)
        self.assertTrue(all(t.isascii() for t in texts(captured)))
        # No TUI output path calls the legacy bidi utility, even for names.
        from prompt_toolkit.input.defaults import create_pipe_input
        from prompt_toolkit.output import DummyOutput
        with create_pipe_input() as pipe,patch.object(mirsa_tui,'rtl',side_effect=AssertionError('bidi forbidden')):
            f=mirsa_tui.code_form(Prompt('Enter code'),input=pipe,output=DummyOutput())
        self.assertEqual(len(f.buffers),1)

    def test_sms_wire_repeat_no_new_auth_same_server_id_mode(self):
        a=test_sms.Tests().account()
        with patch.object(net,'request',return_value=b'{}') as wire:
            a.send_sms_2fa(82);a.send_sms_2fa(82);a.verify_sms_2fa('123456',82)
        self.assertEqual(len(wire.call_args_list),3)
        for i,call in enumerate(wire.call_args_list):
            self.assertEqual(call.kwargs['method'],'PUT' if i<2 else 'POST')
            body=json.loads(call.kwargs['data']);self.assertEqual(body['phoneNumber'],{'id':82});self.assertEqual(body['mode'],'sms')

    def test_security_limit_flags_fatal_even_http_success_or_active_ec(self):
        for field in ('tooManyCodesSent','tooManyCodesValidated','securityCodeLocked','securityCodeCooldown'):
            for status in (200,400,409,412):
                a=test_sms.Tests().account();body=error_body(-22979) if status!=200 else {}
                body['securityCode']={field:True}
                kwargs={'return_value':encoded(body)} if status==200 else {'side_effect':http_error(status,body)}
                with patch.object(net,'request',**kwargs) as wire,self.assertRaises(BoundaryError):a.send_sms_2fa(37)
                wire.assert_called_once()

    def test_real_labels_all_ascii_no_input_transform(self):
        # Constructors only, actual keys/terminal restoration tested separately.
        from prompt_toolkit.input.defaults import create_pipe_input
        from prompt_toolkit.output import DummyOutput
        with create_pipe_input() as pipe:
            f=code_form(Prompt('SMS requested',options=(('Resend SMS','2'),('Switch to push','push'))),input=pipe,output=DummyOutput())
            self.assertEqual(list(f.action_controls.values()),['2','push'])
            f.buffers[0].text='１２٣ABC'
            self.assertEqual(f.buffers[0].text,'１２٣ABC')
