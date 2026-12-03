"""Synthetic terminal interaction only. Never creates an Apple account/session."""
import asyncio
import io
import unittest
from prompt_toolkit.input.defaults import create_pipe_input
from prompt_toolkit.output.vt100 import Vt100_Output
from prompt_toolkit.data_structures import Size
from prompt_toolkit.output.color_depth import ColorDepth
from mirsa_tui import Form

class Tests(unittest.TestCase):
    def exercise(self, steps, *, secret=True, empty=False, size=(25,72), cancel=False):
        text=io.StringIO(); dimensions=list(size); shots=[];focus=[]
        output=Vt100_Output(text, lambda: Size(*dimensions), term='xterm-256color', default_color_depth=ColorDepth.DEPTH_24_BIT, enable_cpr=False)
        with create_pipe_input() as pipe:
            form=Form('Mirsa · تسجيل الدخول','Apple فقط', [('Apple ID',False),('كلمة السر',secret)], 'تسجيل الدخول',input=pipe,output=output, allow_empty=empty)
            errors=[]
            async def keys():
                try:
                    await asyncio.sleep(.05)
                    for step in steps:
                        if isinstance(step,tuple):
                            dimensions[:]=step;form.app._on_resize()
                        else:pipe.send_text(step)
                        await asyncio.sleep(.06)
                        screen=form.app.renderer.last_rendered_screen
                        if screen:
                            shots.append('\n'.join(''.join(row[x].char for x in range(dimensions[1])) for _,row in sorted(screen.data_buffer.items())))
                        focus.append(next((i for i,c in enumerate(form.controls) if form.app.layout.has_focus(c)),None))
                except asyncio.CancelledError:pass
                except BaseException as e:errors.append(e)
                finally:
                    if not form.app.is_done:form.app.exit(exception=AssertionError('test did not finish'))
            form.app.pre_run_callables.append(lambda: form.app.create_background_task(keys()))
            if cancel:
                with self.assertRaises(KeyboardInterrupt):form.run()
                result=None
            else:result=form.run()
            self.assertFalse(errors,repr(errors))
            self.assertTrue(all(not b.text and not b._undo_stack for b in form.buffers))
        raw=text.getvalue()
        self.assertIn('\x1b[?1049h',raw)
        self.assertIn('\x1b[?1049l',raw)
        self.assertNotIn('\x1b[?1000h',raw)
        return result,raw,shots,focus

    def test_explicit_button_required_and_password_never_redrawn(self):
        result,raw,shots,focus=self.exercise(['synthetic@example.invalid','\r','SECRETPASSWORD','\r','\r'])
        self.assertEqual(result,('synthetic@example.invalid','SECRETPASSWORD'))
        self.assertIn(2,focus)
        self.assertNotIn('SECRETPASSWORD',raw)
        self.assertTrue(any('********' in s for s in shots))
        self.assertTrue(any('Mirsa' in s and 'Apple ID' in s for s in shots))

    def test_tab_shift_tab_arrows_and_editing_stay_local(self):
        result,raw,shots,focus=self.exercise(['emailx\x7f@example.invalid','\t','passW','\x1b[D','X','\x1b[B','\x1b[A','\x1b[Z','\x1b[B','\x1b[B','\r'])
        self.assertEqual(result,('email@example.invalid','passXW'))
        self.assertNotIn('passXW',raw)
        self.assertIn(0,focus);self.assertIn(1,focus);self.assertIn(2,focus)

    def test_escape_goes_back_then_cancels_no_submission(self):
        _,raw,shots,focus=self.exercise(['fixture@example.invalid','\t','DONTLOGTHIS','\x1b','\x1b'],cancel=True)
        self.assertNotIn('DONTLOGTHIS',raw)
        self.assertIn(0,focus)

    def test_ctrl_c_restores_terminal_and_clears_buffer(self):
        _,raw,_,_=self.exercise(['fixture@example.invalid','\t','NEVERPRINT','\x03'],cancel=True)
        self.assertNotIn('NEVERPRINT',raw)

    def test_resize_narrow_scroll_no_secret_disclosure(self):
        result,raw,shots,_=self.exercise(['a@b.invalid','\t','123456',(12,22),'\t',(30,80),'\r'])
        self.assertEqual(result,('a@b.invalid','123456'));self.assertNotIn('123456',raw)
        self.assertTrue(any('***' in s for s in shots))

    def test_empty_fields_do_not_submit(self):
        result,raw,_,_=self.exercise(['\r','\r','\r','\x03'],cancel=True)
        self.assertIsNone(result)

    def test_empty_twofactor_choice_preserved_for_one_push(self):
        result,_,_,_=self.exercise(['\r','\r','\r'],empty=True)
        self.assertEqual(result,('',''))

    def test_twofactor_code_masked(self):
        result,raw,_,_=self.exercise(['choice','\t','987654','\t','\r'])
        self.assertEqual(result,('choice','987654'));self.assertNotIn('987654',raw)

if __name__=='__main__':unittest.main()
