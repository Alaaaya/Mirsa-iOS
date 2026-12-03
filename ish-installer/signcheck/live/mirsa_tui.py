"""Presentation only. Never imports account/network code or persists field contents.

prompt_toolkit owns raw mode, alternate screen, cursor and resize cleanup.
Mouse reporting is intentionally off because iSH taps are not verified.
"""
from dataclasses import dataclass
import re
import arabic_reshaper
from bidi.algorithm import get_display
from prompt_toolkit import Application
from prompt_toolkit.application import get_app
from prompt_toolkit.buffer import Buffer
from prompt_toolkit.clipboard import DummyClipboard
from prompt_toolkit.history import DummyHistory
from prompt_toolkit.key_binding import KeyBindings
from prompt_toolkit.layout import HSplit, VSplit, Window, Layout, ScrollablePane
from prompt_toolkit.layout.controls import BufferControl, FormattedTextControl
from prompt_toolkit.layout.processors import PasswordProcessor
from prompt_toolkit.layout.containers import WindowAlign
from prompt_toolkit.styles import Style

STYLE = Style.from_dict({
    "": "bg:#111014 #efedf5",
    "title": "bold #f1eafb", "accent": "#ad82f5", "dim": "#8d8798",
    "field": "bg:#242127 #f3effa", "label": "bg:#242127 #a8a1b3",
    "active": "bg:#242127 #b58aff bold", "edge": "bg:#242127 #b58aff",
    "button": "bg:#30213f #bb91f5 bold", "button.focused": "bg:#663ca0 #ffffff bold",
    "error": "#dfa1be",
})


def rtl(text):
    # Shape presentation labels only. Never transform credentials or code bytes.
    return "\n".join(get_display(arabic_reshaper.reshape(line), base_dir="R")
                     if re.search(r"[\u0600-\u06ff]", line) else line
                     for line in text.split("\n"))


@dataclass(frozen=True)
class Prompt:
    message: str
    kind: str = "code"
    options: tuple = ()
    sms_fallback: bool = False


class Form:
    def __init__(self, title, subtitle, fields, button, *, note="", allow_empty=False, input=None, output=None, actions=(), validator=None):
        # Fields are (Arabic label, secret). Password/code processors mask EVERY redraw.
        self.buffers = [Buffer(multiline=False, history=DummyHistory()) for _ in fields]
        self.controls = []
        self.message = ""
        self.allow_empty = allow_empty
        self.validator = validator
        def line(text, style="class:dim", height=1):
            return Window(FormattedTextControl(lambda: rtl(text() if callable(text) else text)), style=style, height=height, wrap_lines=True, dont_extend_height=True)
        body = [line(title, "class:title"), Window(height=1, char="━", style="class:accent"),
                Window(height=1), line(subtitle, "", height=None)]
        for (label, secret), buffer in zip(fields, self.buffers):
            control = BufferControl(buffer=buffer, input_processors=[PasswordProcessor()] if secret else [])
            self.controls.append(control)
            def active(c=control):
                return get_app().layout.has_focus(c)
            # Full-width 3-row gray input block, left accent for the active field.
            label_window = Window(FormattedTextControl(rtl(label)), height=1,
                                  style=lambda a=active: "class:active" if a() else "class:label")
            inner = HSplit([label_window, Window(control, height=1, wrap_lines=False, style="class:field"),
                            Window(height=1, style="class:field")])
            bar = Window(FormattedTextControl(lambda a=active: "▌\n▌\n▌" if a() else " \n \n "), width=1, style="class:edge")
            body.extend([VSplit([bar, Window(width=1, style="class:field"), inner]), Window(height=1)])
        self.submit = FormattedTextControl("\n" + rtl(button) + "\n", focusable=True) if button else None
        self.action_controls = {}
        buttons = ([(self.submit, None)] if self.submit else [])
        for label, value in actions:
            control = FormattedTextControl("\n" + rtl(label) + "\n", focusable=True)
            self.action_controls[control] = value
            buttons.append((control, value))
        for control, _ in buttons:
            self.controls.append(control)
            body.extend([Window(control, height=3, align=WindowAlign.CENTER,
                         style=lambda c=control: "class:button.focused" if get_app().layout.has_focus(c) else "class:button"), Window(height=1)])
        body.extend([line(lambda: self.message, "class:error"), line(note, height=None)])
        footer = line("Tab / الأسهم للتنقّل   Enter للمتابعة   Esc للرجوع   Ctrl+C للإلغاء", height=2)
        layout = Layout(HSplit([ScrollablePane(HSplit(body), show_scrollbar=False), footer]), focused_element=self.controls[0])
        keys = KeyBindings()
        def move(delta):
            current = next((i for i,c in enumerate(self.controls) if layout.has_focus(c)),0)
            layout.focus(self.controls[(current+delta) % len(self.controls)])
        for key in ("tab", "down"):
            keys.add(key)(lambda e: move(1))
        for key in ("s-tab", "up"):
            keys.add(key)(lambda e: move(-1))
        @keys.add("enter", eager=True)
        def enter(event):
            selected = next((c for c in self.action_controls if layout.has_focus(c)), None)
            if selected is not None:
                event.app.exit(result=self.action_controls[selected])
                return
            if self.submit is None or not layout.has_focus(self.submit):
                move(1)
                return
            values = tuple(b.text for b in self.buffers)
            if not self.allow_empty and any(not x.strip() for x in values):
                self.message = "عبّي الحقول المطلوبة أولاً"
                return
            if self.validator and not self.validator(values):
                self.message = "أدخل رمز من ست خانات إنكليزية"
                return
            event.app.exit(result=values)
        @keys.add("escape", eager=True)
        def back(event):
            if layout.has_focus(self.controls[0]):
                event.app.exit(exception=KeyboardInterrupt())
            else:
                move(-1)
        @keys.add("c-c", eager=True)
        @keys.add("c-d", eager=True)
        def cancel(event):
            event.app.exit(exception=KeyboardInterrupt())
        self.app = Application(layout=layout, key_bindings=keys, full_screen=True,
                               mouse_support=False, clipboard=DummyClipboard(), style=STYLE,
                               input=input, output=output, erase_when_done=True)
        self.app.ttimeoutlen = 0.05
    def run(self):
        try:
            return self.app.run()
        finally:
            # Drop edit/undo histories on success, cancellation and terminal failure.
            for b in self.buffers:
                b.reset()


def sign_in():
    return Form("Mirsa · تسجيل الدخول", "محاولة دخول واحدة وتثبيت التطبيق التجريبي فقط", 
                [("Apple ID", False), ("كلمة السر", True)], "موافقة وتسجيل الدخول",
                note="كلمة السر بتنرسل لـ Apple فقط. محاولة واحدة بلا إعادة عند الخطأ.").run()


def choice_form(prompt, **kwargs):
    return Form("Mirsa · التحقق بخطوتين", prompt.message, [], None,
                actions=prompt.options,
                note="خليك داخل iSH وخلي الشاشة شغّالة. ما في ضمان لبقاء الجلسة بالخلفية.", **kwargs)


def code_form(prompt, **kwargs):
    return Form("Mirsa · التحقق بخطوتين", prompt.message,
                [("رمز التحقق · 6 خانات", True)], "تأكيد الرمز",
                validator=lambda values: bool(re.fullmatch(r"[0-9]{6}", values[0])),
                actions=(("ابعتلي SMS", "2"),) if prompt.sms_fallback else (),
                note="خليك داخل iSH. الإشعار أو SMS ممكن يظهر فوق، ووصوله مو مضمون. الرمز ما بينحفظ.", **kwargs)


def secret_prompt(prompt):
    if not isinstance(prompt, Prompt):
        prompt = Prompt(prompt)
    if prompt.kind == "choice":
        return choice_form(prompt).run()
    result = code_form(prompt).run()
    return result[0] if isinstance(result, tuple) else result


def text_prompt(prompt):
    if not isinstance(prompt, Prompt) or prompt.kind != "choice":
        raise ValueError("An explicit button selection is required")
    return choice_form(prompt).run()
