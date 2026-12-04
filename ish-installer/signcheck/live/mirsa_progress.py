"""Terminal presentation only. No account, protocol or persistence code.

Plain mode (pipes, logs, tests): English labels and word wrapping only, exactly as
before. Never shape or reorder text. User values remain on their own lines.

Dashboard mode (an interactive terminal, after start()): a Mirsa logo, one bordered
box of steps redrawn in place with plain ANSI cursor movement (no curses), green
done / purple current / dim pending / yellow warning / red failed marks, a purple
percentage bar with elapsed time and an overall bar. Redraws happen only when the
installer calls in (no signals, timers or threads). 256-colour by default,
truecolor when COLORTERM says so, 16 colours otherwise, no colour with NO_COLOR.
MIRSA_ASCII=1 (or a non-UTF-8 terminal) uses ASCII marks, borders and logo.
Machine-readable lines (error summary) stay contiguous: colour codes wrap whole
lines only.
"""
import os
import re
import shutil
import sys
import time
import unicodedata
from wcwidth import wcswidth

_ARABIC = re.compile(r'[\u0600-\u06ff\u0750-\u077f\u08a0-\u08ff\ufb50-\ufdff\ufe70-\ufeff]')
_LATIN_VALUE = re.compile(r'[A-Za-z0-9]')
_ANSI = re.compile(r'\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*(?:\x07|$))')

def _clean(text):
    # Suppress ANSI, CR, directional overrides and other terminal controls.
    text = _ANSI.sub('', str(text).replace('\t', ' '))
    return ''.join(c for c in text if c == '\n' or not unicodedata.category(c).startswith('C'))

def _visual(text):
    # Preserve user-provided values exactly; labels are English at their source.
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
    # Reserve one cell to avoid autowrap-on-last-column across iSH/PTY variants.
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
        return ('\x1b[1m' + text + '\x1b[0m') if bold and mode else text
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
        return '%ds' % seconds
    if seconds < 3600:
        return '%dm%02ds' % divmod(seconds, 60)
    hours, rest = divmod(seconds, 3600)
    return '%dh%02dm' % (hours, rest // 60)

LOGO_UNICODE = ('╔╦╗ ╦ ╦═╗ ╔═╗ ╔═╗', '║║║ ║ ╠╦╝ ╚═╗ ╠═╣', '╩ ╩ ╩ ╩╚═ ╚═╝ ╩ ╩')
LOGO_ASCII = (' __  __ ___ ___  ___   _', '|  \\/  |_ _| _ \\/ __| /_\\', '| |\\/| || ||   /\\__ \\/ _ \\', '|_|  |_|___|_|_\\|___/_/ \\_\\')
GLYPHS_UNICODE = {'done': '✓', 'current': '●', 'pending': '○', 'warn': '!', 'failed': '✗',
                  'skipped': '–', 'fill': '█', 'empty': '░', 'h': '─', 'v': '│',
                  'tl': '┌', 'tr': '┐', 'bl': '└', 'br': '┘', 'dot': '·', 'more': '…'}
GLYPHS_ASCII = {'done': '+', 'current': '*', 'pending': 'o', 'warn': '!', 'failed': 'x',
                'skipped': '-', 'fill': '#', 'empty': '.', 'h': '-', 'v': '|',
                'tl': '+', 'tr': '+', 'bl': '+', 'br': '+', 'dot': '-', 'more': '...'}
MARK_ROLE = {'done': 'green', 'current': 'purple', 'pending': 'dim', 'warn': 'yellow',
             'failed': 'red', 'skipped': 'dim'}

# Update-flow steps with rough typical durations (seconds) for the overall bar.
UPDATE_STEPS = (
    ('device', 'Device & pairing', 10), ('signin', 'Apple sign-in', 25),
    ('certificate', 'Certificate', 8), ('appid', 'App ID & group', 10),
    ('profiles', 'Profiles', 8), ('signing', 'Local signing', 250),
    ('upload', 'Uploading to iPhone', 180), ('install', 'Installing', 90),
    ('cleanup', 'Staging cleanup', 1), ('handoff', 'Session handoff', 5),
)
HIDDEN_UNLESS_USED = frozenset(('cleanup',))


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
        self.clock = clock
        self.mode = color_mode(self.out) if mode is None else mode
        self.glyph = GLYPHS_UNICODE if (unicode_ok(self.out) if unicode is None else unicode) else GLYPHS_ASCII
        self.size = size or (lambda: shutil.get_terminal_size(fallback=(80, 24)))
        self.steps = [Step(k, label, w) for k, label, w in steps]
        self.commit = commit if re.fullmatch(r'[0-9a-f]{7,40}', commit or '') else 'local'
        # iSH does not shape Arabic reliably and installer logs are English-only,
        # so the Arabic wordmark is opt-in (MIRSA_ARABIC_LOGO=1).
        self.arabic = (os.environ.get('MIRSA_ARABIC_LOGO') == '1') if arabic is None else arabic
        self.started = clock()
        self.drawn = 0
        self.last_draw = None
        self.closed = False
        self.current = None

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
        return max(24, min(cols - 1, 64))

    def overall(self):
        total = sum(s.weight for s in self.steps if s.key not in HIDDEN_UNLESS_USED)
        done = 0.0
        for s in self.steps:
            if s.key in HIDDEN_UNLESS_USED:
                continue
            if s.state in ('done', 'warn', 'failed', 'skipped'):
                done += s.weight
            elif s.state == 'current':
                done += s.weight * (s.fraction if s.fraction is not None else
                                    min(.9, (self.clock() - s.started) / max(1, s.weight)))
        return max(0.0, min(1.0, done / total)) if total else 0.0

    def bar(self, fraction, length, estimated=False):
        g = self.glyph
        filled = int(round(length * fraction))
        pct = ('~' if estimated else '') + '%d%%' % int(fraction * 100)
        fill = paint(g['fill'] * filled, 'purple', self.mode) if filled else ''
        empty = paint(g['empty'] * (length - filled), 'track', self.mode) if length > filled else ''
        return fill + empty, pct

    def logo(self):
        g = self.glyph
        art = LOGO_UNICODE if g is GLYPHS_UNICODE else LOGO_ASCII
        rows = [paint('  ' + line, 'purple' if i < len(art) - 1 else 'purple2', self.mode, bold=True)
                for i, line in enumerate(art)]
        if self.arabic and g is GLYPHS_UNICODE:
            rows[-1] += '   ' + paint('مرسى', 'text', self.mode)
        rows.append(paint('  Mirsa installer ' + g['dot'] + ' ' + self.commit[:8], 'dim', self.mode))
        rows.append('')
        return rows

    def _row(self, inner, body, right='', right_role='dim'):
        v = paint(self.glyph['v'], 'dim', self.mode)
        pad = inner - visible_width(body) - visible_width(right)
        return v + ' ' + body + ' ' * max(1, pad) + (paint(right, right_role, self.mode) if right else '') + ' ' + v

    def box(self):
        g, mode = self.glyph, self.mode
        width = self.width()
        inner = width - 4
        now = self.clock()
        rows = [paint(g['tl'] + g['h'] * (width - 2) + g['tr'], 'dim', mode)]
        visible = [s for s in self.steps if not (s.key in HIDDEN_UNLESS_USED and s.state == 'pending')]
        for s in visible:
            mark = paint(g[s.state], MARK_ROLE[s.state], mode, bold=s.state != 'pending')
            if s.state == 'current':
                right, role = g['more'], 'purple'
            elif s.state in ('warn', 'failed', 'skipped'):
                right = s.status_text or {'warn': 'warn', 'failed': 'failed', 'skipped': 'skipped'}[s.state]
                role = MARK_ROLE[s.state] if s.state != 'skipped' else 'dim'
            elif s.state == 'done' and s.started is not None and s.ended is not None:
                right, role = duration(s.ended - s.started), 'dim'
            else:
                right, role = '', 'dim'
            label = s.label + ('  ' + s.suffix if s.suffix else '')
            label = clip(label, max(4, inner - 3 - visible_width(right) - 1))
            label_role = 'dim' if s.state == 'pending' else 'text'
            rows.append(self._row(inner, mark + ' ' + paint(label, label_role, mode), right, role))
            if s.state == 'current':
                bar_len = max(6, min(24, inner - 18))
                fraction = s.fraction
                estimated = s.estimated
                if fraction is None:
                    fraction, estimated = min(.95, (now - s.started) / max(1, s.weight)), True
                drawn, pct = self.bar(fraction, bar_len, estimated)
                tail = paint(' ' + pct, 'purple', mode, bold=True) + paint('  ' + duration(now - s.started), 'dim', mode)
                rows.append(self._row(inner, '  ' + drawn + tail))
                if s.info:
                    rows.append(self._row(inner, '  ' + paint(clip(s.info, inner - 3), 'cyan', mode)))
                if s.note:
                    rows.append(self._row(inner, '  ' + paint(clip(s.note, inner - 3), 'dim', mode)))
            elif s.state in ('failed', 'warn'):
                for i, detail in enumerate(s.details):
                    role = 'red' if (s.state == 'failed' and i == 0) else ('yellow' if (s.state == 'warn' and i == 0) else 'dim')
                    rows.append(self._row(inner, '  ' + paint(clip(detail, inner - 3), role, mode)))
        rows.append(paint(g['bl'] + g['h'] * (width - 2) + g['br'], 'dim', mode))
        rows.append('')
        bar_len = max(6, min(24, width - 22))
        drawn, pct = self.bar(self.overall(), bar_len)
        rows.append(paint('Overall ', 'dim', mode) + drawn + paint(' ' + pct, 'purple', mode, bold=True)
                    + paint('  ' + duration(now - self.started), 'dim', mode))
        if g is GLYPHS_ASCII:
            rows = [r.replace('…', '~') for r in rows]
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
        rows = self._compact(self.box())
        text = ''
        if self.drawn:
            text += '\r\x1b[%dA\x1b[J' % self.drawn
        text += '\n'.join(rows) + '\n'
        try:
            self.out.write(text)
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
            block = '\n'.join(lines(text))
            if block:
                target.write(paint(block, role, self.mode) + '\n')
            target.flush()
        except (OSError, ValueError):
            pass
        if not self.closed:
            self.draw(force=True)

    def start(self):
        try:
            self.out.write('\n'.join(self.logo()) + '\n')
            self.out.flush()
        except (OSError, ValueError):
            pass
        self.draw(force=True)

    def close(self):
        if not self.closed:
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
    for i, line in enumerate(lines(text)):
        if mode:
            line = paint((prefix if i == 0 else ' ' * len(prefix)) + line, role, mode, bold=bold)
        print(line, file=file, flush=True)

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
                board.current.suffix = '%d/%d bundles' % (min(len(seen), n), n)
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
        block = '\n'.join(lines(text))
        if block:
            print(paint(block, 'red' if file is sys.stderr else 'dim', mode), file=file, flush=True)
        return
    for line in lines(text):
        print(line, file=file, flush=True)
