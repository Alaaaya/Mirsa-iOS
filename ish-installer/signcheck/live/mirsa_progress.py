"""Plain terminal presentation only. No account, protocol or persistence code.

English labels and word wrapping only. Never shape or reorder text.
User values remain on their own lines.
"""
import re
import shutil
import sys
import unicodedata
from wcwidth import wcswidth

_ARABIC = re.compile(r'[\u0600-\u06ff\u0750-\u077f\u08a0-\u08ff\ufb50-\ufdff\ufe70-\ufeff]')
_LATIN_VALUE = re.compile(r'[A-Za-z0-9]')

def _clean(text):
    # Suppress ANSI, CR, directional overrides and other terminal controls.
    text = re.sub(r'\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*(?:\x07|$))', '', str(text).replace('\t', ' '))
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

def progress(text, *, file=None):
    file = sys.stdout if file is None else file
    # Query width on every message, so a resize affects the next progress line.
    for line in lines(text):
        print(line, file=file, flush=True)
