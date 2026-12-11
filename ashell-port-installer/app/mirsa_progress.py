"""Mirsa terminal presentation. Measured progress only, no background work.

Arabic stays in logical Unicode order for a-Shell to shape. Every untrusted
value is stripped of terminal and bidi controls before styling. Prompts retain
exclusive ownership of their alternate screen. No signing/protocol imports.
"""
import os
import re
import shutil
import sys
import time
import unicodedata
from wcwidth import wcswidth
from terminal_locale import tr, language

_ARABIC = re.compile(r'[\u0600-\u06ff\u0750-\u077f\u08a0-\u08ff\ufb50-\ufdff\ufe70-\ufeff]')
_LATIN_VALUE = re.compile(r'[A-Za-z0-9]')
_ANSI = re.compile(r'\x1b(?:\[[0-?]*[ -/]*[@-~]|\](?:(?!\x07|\x1b\\)[\s\S])*(?:\x07|\x1b\\))')

def _clean(text):
    # Suppress ANSI, CR, directional overrides and other terminal controls.
    text = _ANSI.sub('', str(text).replace('\t', ' '))
    return ''.join(c for c in text if c in ('\n', '\u200c', '\u200d') or not unicodedata.category(c).startswith('C'))

def safe_output(text, stream):
    # ASCII-only/legacy terminal encodings must not abort an installation.
    encoding = getattr(stream, 'encoding', None) or 'utf-8'
    try:
        return str(text).encode(encoding, errors='replace').decode(encoding)
    except LookupError:
        return str(text).encode('ascii', errors='replace').decode('ascii')


def _visual(text):
    # Keep logical Unicode order; never reverse Arabic or Latin identifiers.
    return text

def _fit_word(word, width):
    if wcswidth(_visual(word)) <= width:
        return word
    # A single word wider than the display cannot wrap without splitting it.
    # Elide it instead. Keep all other words and never trigger terminal wrapping.
    prefix = ''
    for ch in word:
        if wcswidth(_visual(prefix + ch + '…')) > width:
            break
        prefix += ch
    return prefix + '…' if prefix else '…'

def lines(text, columns=None):
    # Reserve one cell to avoid autowrap-on-last-column across a-Shell mini/PTY variants.
    columns = shutil.get_terminal_size(fallback=(80, 24)).columns if columns is None else columns
    width = max(1, columns - 1)
    result = []
    for paragraph in _clean(text).split('\n'):
        groups = [(False, paragraph.split())]
        for _, words in groups:
            line = ''
            for word in words:
                word = _fit_word(word, width)
                candidate = (line + ' ' + word).strip()
                if line and wcswidth(_visual(candidate)) > width:
                    result.append(_visual(line));line = word
                else:
                    line = candidate
            if line:
                result.append(_visual(line))
    return result

# ---------------------------------------------------------------------------
# Styling

# (truecolor, xterm-256 index, basic SGR) per role, from the approved mockup.
PALETTE = {
    'purple': ((168, 110, 255), 135, '95'), 'purple2': ((120, 70, 220), 98, '35'),
    'green': ((74, 222, 128), 78, '92'), 'red': ((248, 90, 90), 203, '91'),
    'dim': ((140, 132, 165), 103, '37'), 'text': ((225, 215, 255), 189, '97'),
    'yellow': ((250, 204, 21), 220, '93'), 'cyan': ((125, 211, 252), 117, '96'),
    'track': ((60, 50, 85), 60, '90'),
}

def color_mode(stream=None, env=None):
    """None (not a terminal), 'mono', '16', '256' or 'true'."""
    stream = sys.stdout if stream is None else stream
    env = os.environ if env is None else env
    try:
        if not stream.isatty():
            return None
    except (AttributeError, ValueError, OSError):
        return None
    term = env.get('TERM', '')
    if term == 'dumb':
        return None
    if 'NO_COLOR' in env:
        return 'mono'
    if env.get('COLORTERM', '').lower() in ('truecolor', '24bit'):
        return 'true'
    return '256' if '256' in term else '16'

def unicode_ok(stream=None, env=None):
    stream = sys.stdout if stream is None else stream
    env = os.environ if env is None else env
    if env.get('MIRSA_ASCII') == '1':
        return False
    encoding = (getattr(stream, 'encoding', '') or '').lower().replace('-', '').replace('_', '')
    return encoding in ('utf8', 'utf8sig')

def paint(text, role, mode, bold=False):
    if not mode or mode == 'mono' or role not in PALETTE:
        return text
    rgb, index, basic = PALETTE[role]
    if mode == 'true':
        code = '38;2;%d;%d;%d' % rgb
    elif mode == '256':
        code = '38;5;%d' % index
    else:
        code = basic
    return '\x1b[' + ('1;' if bold else '') + code + 'm' + text + '\x1b[0m'

def visible_width(text):
    return max(0, wcswidth(_ANSI.sub('', text)))

def clip(text, width):
    """Plain text clipped to display width with an ellipsis."""
    text = _clean(text).replace('\n', ' ')
    if wcswidth(text) <= width:
        return text
    out = ''
    for ch in text:
        if wcswidth(out + ch + '…') > width:
            break
        out += ch
    return out + '…' if width > 0 else ''

def duration(seconds):
    seconds = max(0, int(seconds))
    if seconds < 60:
        return ('%dث' if language() == 'ar' else '%ds') % seconds
    if seconds < 3600:
        return ('%dد%02dث' if language() == 'ar' else '%dm%02ds') % divmod(seconds, 60)
    hours, rest = divmod(seconds, 3600)
    return ('%dس%02dد' if language() == 'ar' else '%dh%02dm') % (hours, rest // 60)

# Five-cell block letters. Every row shares one origin, never centered alone.
LOGO_ASCII = ('#   # ##### ####   ####  ### ',
              '## ##   #   #   # #     #   #',
              '# # #   #   ####   ###  #####',
              '#   #   #   #  #      # #   #',
              '#   # ##### #   # ####  #   #')
GLYPHS_UNICODE = {'done': '✓', 'current': '●', 'pending': '·', 'warn': '!', 'failed': '✗',
                  'skipped': '–', 'fill': '█', 'empty': '░', 'h': '─', 'v': '│',
                  'tl': '╭', 'tr': '╮', 'bl': '╰', 'br': '╯', 'dot': '·', 'more': '…'}
GLYPHS_ASCII = {'done': '+', 'current': '*', 'pending': 'o', 'warn': '!', 'failed': 'x',
                'skipped': '-', 'fill': '#', 'empty': '.', 'h': '-', 'v': '|',
                'tl': '+', 'tr': '+', 'bl': '+', 'br': '+', 'dot': '-', 'more': '...'}
MARK_ROLE = {'done': 'green', 'current': 'purple', 'pending': 'dim', 'warn': 'yellow',
             'failed': 'red', 'skipped': 'dim'}

# Step weights retained for API compatibility, never used for invented progress.
UPDATE_STEPS = (
    ('device', 'Device & pairing', 10), ('signin', 'Apple sign-in', 25),
    ('certificate', 'Certificate', 8), ('appid', 'App ID & group', 10),
    ('profiles', 'Profiles', 8), ('signing', 'Local signing', 250),
    ('upload', 'Uploading to iPhone', 180), ('install', 'Installing', 90),
    ('cleanup', 'Staging cleanup', 1), ('handoff', 'Session handoff', 5),
)
HIDDEN_UNLESS_USED = frozenset(('cleanup',))


# Literal ASCII glyphs stay left-to-right even in an Arabic terminal. No device
# code leaves this local renderer or enters the diagnostic/progress channel.
PIN_DIGITS = {
    '0': ('###', '# #', '# #', '# #', '###'),
    '1': (' # ', '## ', ' # ', ' # ', '###'),
    '2': ('###', '  #', '###', '#  ', '###'),
    '3': ('###', '  #', '###', '  #', '###'),
    '4': ('# #', '# #', '###', '  #', '  #'),
    '5': ('###', '#  ', '###', '  #', '###'),
    '6': ('###', '#  ', '###', '# #', '###'),
    '7': ('###', '  #', '  #', '  #', '  #'),
    '8': ('###', '# #', '###', '# #', '###'),
    '9': ('###', '# #', '###', '  #', '###'),
}

def pairing_block(pin, width=38, mode=None):
    if not isinstance(pin, str) or not re.fullmatch(r'[0-9]{6}', pin):
        raise ValueError('Invalid local pairing code')
    # A complete spaced row is retained on narrow phone terminals. Never crop
    # the PIN or mix Arabic characters into its line (bidi digit ordering).
    width = max(13, min(width, 64))
    inner = width - 4
    label = tr('Pairing code')
    contents = [label]
    if inner >= 23:
        contents += [' '.join(PIN_DIGITS[d][row] for d in pin) for row in range(5)]
    contents += [' '.join(pin)]
    inner = max(inner, max(visible_width(line) for line in contents))
    border = '+' + '=' * (inner + 2) + '+'
    rows = [border]
    for content in contents:
        gap = inner - visible_width(content)
        rows.append('| ' + ' ' * (gap // 2) + content + ' ' * (gap - gap // 2) + ' |')
    rows.append(border)
    return [paint(line, 'yellow', mode, bold=True) for line in rows]



def diagnostic_text(summary):
    if language() != 'ar':
        return summary
    # Keep technical identifiers intact; translate their human-facing labels.
    labels = {'stage': 'Stage', 'substage': 'Step', 'local_class': 'Error type',
              'protocol_error': 'Error code', 'HTTP': 'Error code'}
    rows = [tr('Diagnostic details')]
    for part in summary.split():
        key, equals, value = part.partition('=')
        rows.append(tr(labels.get(key, 'Details')) if equals else tr('Details'))
        rows.append(tr(value) if equals else part)
    return '\n'.join(rows)


def show_pairing_code(pin, out=None):
    # Do not use paragraph wrapping: it would collapse the large ASCII glyphs.
    out = sys.stdout if out is None else out
    width = max(13, shutil.get_terminal_size(fallback=(80, 24)).columns - 1)
    block = pairing_block(pin, width, color_mode(out))
    out.write(safe_output('\n'.join(block) + '\n', out))
    out.flush()


class Step:
    __slots__ = ('key', 'label', 'weight', 'state', 'started', 'ended', 'note', 'details',
                 'fraction', 'estimated', 'info', 'suffix', 'status_text')

    def __init__(self, key, label, weight):
        self.key, self.label, self.weight = key, label, weight
        self.state = 'pending'
        self.started = self.ended = None
        self.note = ''
        self.details = []
        self.fraction = None
        self.estimated = False
        self.info = ''
        self.suffix = ''
        self.status_text = ''


class Dashboard:
    def __init__(self, steps=UPDATE_STEPS, out=None, commit='', clock=time.monotonic,
                 mode=None, unicode=None, size=None, arabic=None):
        self.out = sys.stdout if out is None else out
        self.lang = language()
        self.clock = clock
        self.mode = color_mode(self.out) if mode is None else mode
        self.glyph = GLYPHS_UNICODE if (unicode_ok(self.out) if unicode is None else unicode) else GLYPHS_ASCII
        self.size = size or (lambda: shutil.get_terminal_size(fallback=(80, 24)))
        self.steps = [Step(k, label, w) for k, label, w in steps]
        self.commit = commit if re.fullmatch(r'[0-9a-f]{7,40}', commit or '') else 'local'
        # Keep logical Arabic ordering; a-Shell mini owns shaping and bidi.
        # Wordmark remains a compatibility option.
        self.arabic = (os.environ.get('MIRSA_ARABIC_LOGO') == '1') if arabic is None else arabic
        self.started = clock()
        self.drawn = 0
        self.last_draw = None
        self.closed = False
        self.current = None
        self._pairing_pin = None

    # -- state ---------------------------------------------------------------
    def find(self, key):
        return next((s for s in self.steps if s.key == key), None)

    def begin(self, key, note=''):
        step = self.find(key)
        if step is None or self.closed:
            return
        now = self.clock()
        if self.current is not None and self.current is not step and self.current.state == 'current':
            self.current.state = 'done'
            self.current.ended = now
            self.current.fraction = None
            self.current.info = ''
        # Earlier steps the flow passed without an explicit call are done.
        for earlier in self.steps[:self.steps.index(step)]:
            if earlier.state == 'pending' and earlier.key not in HIDDEN_UNLESS_USED:
                earlier.state = 'done'
                earlier.started = earlier.ended = earlier.started or now
        step.state = 'current'
        step.started = step.started or now
        step.note = note
        self.current = step
        self.draw(force=True)

    def end(self, key, state='done', note=None, details=(), status_text=''):
        step = self.find(key)
        if step is None or self.closed:
            return
        if step.started is None:
            step.started = self.clock()
        step.state = state if state in MARK_ROLE else 'done'
        step.ended = self.clock()
        step.fraction = None
        step.info = ''
        if note is not None:
            step.note = note
        step.details = [str(d) for d in details if str(d).strip()][:3]
        step.status_text = status_text
        if self.current is step:
            self.current = None
        self.draw(force=True)

    def set_suffix(self, key, suffix):
        step = self.find(key)
        if step is not None:
            step.suffix = suffix

    def progress(self, fraction=None, info=None, estimated=False):
        step = self.current
        if step is None or self.closed:
            return
        if fraction is not None:
            step.fraction = max(0.0, min(1.0, float(fraction)))
            step.estimated = estimated
        if info is not None:
            step.info = info
        self.draw()

    def note(self, text):
        if self.current is not None and not self.closed:
            self.current.note = _clean(text).replace('\n', ' ')
            self.draw()

    def tick(self):
        self.draw()

    # -- rendering -----------------------------------------------------------
    def width(self):
        cols = self.size().columns
        return max(1, min(cols - 1, 64))

    def pairing_code(self, pin):
        # Pairing owns the lifetime. Only six validated ASCII digits are accepted;
        # no copies in step notes, reports, persisted files or above-box history.
        if pin is not None and (not isinstance(pin, str) or not re.fullmatch(r'[0-9]{6}', pin)):
            raise ValueError('Invalid local pairing code')
        self._pairing_pin = pin
        self.draw(force=True)

    def pairing_rows(self):
        return pairing_block(self._pairing_pin, self.width(), self.mode) if self._pairing_pin else []

    def overall(self):
        # A count of finished stages is not a time or byte estimate.
        visible = [s for s in self.steps if s.key not in HIDDEN_UNLESS_USED]
        return sum(s.state == 'done' for s in visible), len(visible)

    def bar(self, fraction, length, estimated=False):
        g = self.glyph
        filled = int(round(length * fraction))
        pct = ('~' if estimated else '') + '%d%%' % int(fraction * 100)
        fill = self.gradient(g['fill'] * filled) if filled else ''
        empty = paint(g['empty'] * (length - filled), 'track', self.mode) if length > filled else ''
        return fill + empty, pct

    def gradient(self, text, first='purple', last='purple2'):
        text = _clean(text)
        if self.mode != 'true':
            middle = len(text) // 2
            return paint(text[:middle], first, self.mode) + paint(text[middle:], last, self.mode)
        start, end = PALETTE[first][0], PALETTE[last][0]
        result = []
        for i, ch in enumerate(text):
            ratio = i / max(1, len(text) - 1)
            rgb = tuple(round(a + (b-a)*ratio) for a,b in zip(start,end))
            result.append('\x1b[38;2;%d;%d;%dm' % rgb + ch)
        return ''.join(result) + '\x1b[0m'

    def logo(self):
        width = self.width()
        # Always use letter-shaped ASCII art, including Unicode terminals.
        art = LOGO_ASCII if width >= max(map(visible_width, LOGO_ASCII)) else ('MIRSA',)
        sparkle = '✦' if self.glyph is GLYPHS_UNICODE else '*'
        rule = self.glyph['h'] * max(0, (width - 3) // 2)
        ornament = clip(rule + ' ' + sparkle + ' ' + rule, width)
        rows = [self.gradient(ornament)]
        origin = max(0, (width-max(map(visible_width, art)))//2)
        for line in art:
            line = clip(line, width)
            if self.glyph is GLYPHS_UNICODE:
                line = line.replace('#', '█')
            rows.append(' ' * origin + self.gradient(line))
        rows.append(self.gradient(ornament))
        for line in lines(tr('Fast. Private. Yours.', self.lang), width+1):
            rows.append(' ' * max(0, (width-visible_width(line))//2) + paint(line, 'cyan', self.mode))
        rows.append(paint(clip('a-Shell mini  ·  ' + self.commit[:8], width), 'dim', self.mode))
        return rows + ['']

    def _row(self, inner, body, right='', right_role='dim'):
        v = paint(self.glyph['v'], 'purple2', self.mode)
        pad = inner - visible_width(body) - visible_width(right)
        return v + ' ' + body + ' ' * max(0, pad) + paint(right, right_role, self.mode) + ' ' + v

    def box(self):
        g, mode, width = self.glyph, self.mode, self.width()
        visible = [s for s in self.steps if not (s.key in HIDDEN_UNLESS_USED and s.state == 'pending')]
        if width < 18:
            # Tiny windows use wrapped plain labels, never over-wide boxes/ANSI.
            return [line for s in visible for line in lines(tr(s.label, self.lang), width+1)]
        inner = width - 4
        def edge(left, right):
            return paint(g[left] + g['h'] * (width-2) + g[right], 'purple2', mode)
        rows = [edge('tl', 'tr')]
        for s in visible:
            role = MARK_ROLE[s.state]
            marker = g[s.state]
            status = '[ ' + (marker if s.state != 'pending' else '...') + ' ]'
            # Leave one cell between label and right-aligned status.
            available = max(0, inner - 2 - visible_width(status) - 1)
            label = clip(tr(s.label, self.lang), available)
            body = paint(marker, role, mode) + ' ' + paint(label, 'dim' if s.state == 'pending' else 'text', mode)
            rows.append(self._row(inner, body, status, role))
            if s.state == 'current':
                if s.fraction is not None and not s.estimated:
                    length = max(1, inner - 7)
                    drawn, pct = self.bar(s.fraction, length)
                    rows.append(self._row(inner, drawn, pct, 'purple'))
                else:
                    rows.append(self._row(inner, paint(clip(tr('Working, please wait', self.lang), inner), 'purple', mode)))
                for text, color in ((s.suffix, 'dim'), (s.info, 'cyan'), (s.note, 'dim')):
                    if text:
                        for line in lines(tr(_clean(text), self.lang), inner+1):
                            rows.append(self._row(inner, paint(line, color, mode)))
            elif s.state in ('failed', 'warn'):
                for detail in s.details:
                    for line in lines(tr(_clean(detail), self.lang), inner+1):
                        rows.append(self._row(inner, paint(line, role, mode)))
        rows.append(edge('bl', 'br'))
        rows.append('')
        # Bottom status frame: cyan to purple, no invented overall percentage.
        completed, total = self.overall()
        status = tr('Stages completed', self.lang) + '  %d/%d' % (completed, total)
        if any(s.state == 'failed' for s in self.steps):
            status = tr('Stopped. No automatic retry.', self.lang)
        elif self.current is not None:
            status = tr(self.current.label, self.lang)
        rows.append(self.gradient(g['tl'] + g['h']*(width-2) + g['tr'], 'cyan', 'purple'))
        for line in lines(status, inner+1):
            rows.append(self._row(inner, paint(line, 'cyan', mode)))
        rows.append(self.gradient(g['bl'] + g['h']*(width-2) + g['br'], 'cyan', 'purple'))
        return rows

    def _compact(self, rows):
        # Never redraw more lines than fit: cursor-up cannot reach scrolled lines.
        limit = max(6, self.size().lines - 2)
        while len(rows) > limit:
            done = [i for i, r in enumerate(rows[1:-3], 1) if self.glyph['done'] in _ANSI.sub('', r)[:4]]
            if len(done) < 2:
                return rows[-limit:]
            rows.pop(done[0])
        return rows

    def draw(self, force=False):
        if self.closed:
            return
        now = self.clock()
        if not force and self.last_draw is not None and now - self.last_draw < .25:
            return
        self.last_draw = now
        rows = self._compact(self.box() + self.pairing_rows())
        if not self.mode:
            rows = [_ANSI.sub('', row) for row in rows]
            self.out.write(safe_output('\n'.join(rows) + '\n', self.out))
            self.out.flush()
            self.drawn = 0
            return
        text = ''
        if self.drawn:
            text += '\r\x1b[%dA\x1b[J' % self.drawn
        text += '\n'.join(rows) + '\n'
        try:
            self.out.write(safe_output(text, self.out))
            self.out.flush()
        except (OSError, ValueError):
            return
        self.drawn = len(rows)

    def above(self, text, role='dim', file=None):
        """Print lines that must stay visible (disclosures) above the live box."""
        target = self.out if file is None else file
        try:
            if self.drawn and target in (self.out, sys.stderr):
                self.out.write('\r\x1b[%dA\x1b[J' % self.drawn)
                self.out.flush()
                self.drawn = 0
            # One colour span per message (terminal width, like plain mode), so a
            # wrapped machine-readable line never has escape codes between words.
            block = '\n'.join(lines(tr(_clean(text))))
            if block:
                target.write(safe_output(paint(block, role, self.mode) + '\n', target))
            target.flush()
        except (OSError, ValueError):
            pass
        if not self.closed:
            self.draw(force=True)

    def start(self):
        try:
            self.out.write(safe_output('\n'.join(self.logo()) + '\n', self.out))
            self.out.flush()
        except (OSError, ValueError):
            pass
        self.draw(force=True)

    def close(self):
        if not self.closed:
            self._pairing_pin = None
            self.draw(force=True)
            self.closed = True


_DASHBOARD = None
_STYLED = False   # set once a dashboard ran: later lines on a terminal stay styled

def started():
    return _STYLED

def start(steps=UPDATE_STEPS, commit=None, out=None):
    """Activate the dashboard on an interactive terminal. Returns it or None."""
    global _DASHBOARD
    out = sys.stdout if out is None else out
    if color_mode(out) is None:
        return None
    try:
        if shutil.get_terminal_size(fallback=(80, 24)).columns < 30:
            return None
    except (OSError, ValueError):
        return None
    global _STYLED
    commit = os.environ.get('MIRSA_INSTALLER_COMMIT', '') if commit is None else commit
    _DASHBOARD = Dashboard(steps, out=out, commit=commit)
    _STYLED = True
    _DASHBOARD.start()
    return _DASHBOARD

def active():
    return _DASHBOARD if _DASHBOARD is not None and not _DASHBOARD.closed else None

def stop():
    global _DASHBOARD
    if _DASHBOARD is not None:
        _DASHBOARD.close()
    _DASHBOARD = None

def begin(key, note=''):
    if active():
        _DASHBOARD.begin(key, note)

def end(key, state='done', note=None, details=(), status_text=''):
    if active():
        _DASHBOARD.end(key, state, note, details, status_text)

def suffix(key, text):
    if active():
        _DASHBOARD.set_suffix(key, text)

def step_progress(fraction=None, info=None, estimated=False):
    if active():
        _DASHBOARD.progress(fraction, info, estimated)

def tick():
    if active():
        _DASHBOARD.tick()

def styled(text, role='text', *, file=None, bold=False, mark=None):
    """Final/summary lines: whole-line colour on a terminal, plain otherwise."""
    file = sys.stdout if file is None else file
    mode = color_mode(file) if _STYLED else None
    glyphs = _DASHBOARD.glyph if _DASHBOARD is not None else GLYPHS_ASCII
    if active() and _DASHBOARD.drawn and file in (sys.stdout, sys.stderr):
        _DASHBOARD.close()
    prefix = (glyphs[mark] + ' ') if mode and mark in glyphs else ''
    for i, line in enumerate(lines(tr(_clean(text)))):
        if mode:
            line = paint((prefix if i == 0 else ' ' * len(prefix)) + line, role, mode, bold=bold)
        print(safe_output(line, file), file=file, flush=True)

_SIGNING_BUNDLE = re.compile(r'bundle ([0-9]{1,4})/([0-9]{1,4})')

def progress(text, *, file=None, keep=False):
    file = sys.stdout if file is None else file
    board = active()
    if board is not None and file is sys.stdout:
        # Informative lines stay visible above the live box; only the frequent
        # "Signing: ..." ticks become the current step's detail line.
        if keep or not str(text).startswith('Signing:'):
            board.above(text)
            return
        # Live step detail inside the box (latest message under the current step).
        match = _SIGNING_BUNDLE.search(str(text))
        if match and board.current is not None and board.current.key == 'signing':
            i, n = int(match[1]), int(match[2])
            if 0 < i <= n:
                # Bundles are signed innermost first (2/3, 3/3, 1/3): count distinct ones.
                seen = vars(board).setdefault('bundles_seen', set())
                seen.add(i)
                board.current.suffix = '%d/%d' % (min(len(seen), n), n)
                board.current.fraction = min(1.0, (len(seen) - 1) / float(n))
                board.current.estimated = False
        board.note(text)
        return
    if board is not None and file is sys.stderr:
        board.above(text, role='red', file=sys.stderr)
        return
    # Query width on every message, so a resize affects the next progress line.
    mode = color_mode(file) if _STYLED else None
    if mode:
        block = '\n'.join(lines(tr(_clean(text))))
        if block:
            print(safe_output(paint(block, 'red' if file is sys.stderr else 'dim', mode), file), file=file, flush=True)
        return
    for line in lines(tr(_clean(text))):
        print(safe_output(line, file), file=file, flush=True)
