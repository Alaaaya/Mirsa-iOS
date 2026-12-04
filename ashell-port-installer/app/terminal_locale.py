"""Offline display-only localization. Never changes protocol/input field values."""
import json
import os
from pathlib import Path
import re

SUPPORTED = ('ar', 'en', 'de', 'ku', 'ckb')

def language(env=None):
    env = os.environ if env is None else env
    raw = env.get('MIRSA_LANG') or env.get('LC_ALL') or env.get('LC_MESSAGES') or env.get('LANG', 'en')
    raw = raw.lower().replace('_', '-').split('.')[0]
    if raw.startswith(('ckb', 'sor')):
        return 'ckb'
    key = raw.split('-')[0]
    return key if key in SUPPORTED else 'en'


def _load(name):
    return json.loads(Path(__file__).with_name(name).read_text(encoding='utf-8'))

CATALOGUE = _load('terminal_translations.json')
ALIASES = _load('terminal_aliases.json')
_SLOT = re.compile(r'\{(value\d+)\}')


def _templates():
    result=[]
    for text in CATALOGUE:
        slots=list(_SLOT.finditer(text))
        if not slots:
            continue
        chunks=[];pos=0
        for match in slots:
            tail=text[match.end():]
            numeric=tail.startswith(('s elapsed','s before','s to','s.','%','/')) or text[:match.start()].endswith('/')
            value_pattern=r'[0-9]+(?:\.[0-9]+)?' if numeric else r'[\s\S]{0,4096}?'
            chunks += [re.escape(text[pos:match.start()]), '(?P<'+match.group(1)+'>'+value_pattern+')']
            pos=match.end()
        chunks.append(re.escape(text[pos:]))
        result.append((len(text)-sum(len(m.group()) for m in slots),text,re.compile(''.join(chunks))))
    return sorted(result,key=lambda row:row[0],reverse=True)

TEMPLATES=_templates()


def _nested(source, values, lang, depth):
    # Only fixed structured descriptions are recursive. Certificate/account/device
    # names, serials, IDs, paths and remote exception strings stay unchanged.
    if source.startswith(('Signing:', 'iOS:')):
        # Only the structured outer status slot is a description. Bundle names
        # and executable arguments inside it are opaque data, even if they are
        # identical to a translated label such as Certificate or Device.
        values['value0']=tr(values['value0'],lang,depth+1)
    elif source.startswith(('Confirm revoking only this certificate', 'تأكيد إلغاء هذه الشهادة فقط')):
        values['value0']=tr(values['value0'],lang,depth+1)
    elif source == 'Confirm {value0}' and values['value0'] in ('push','sms'):
        values['value0']=tr(values['value0'],lang,depth+1)
    elif source.startswith(('Same as the installed Mirsa:', 'Differs from the installed Mirsa:', 'The device did not report the installed ', 'The new profile does not allow the installed ')):
        for key,value in values.items():
            value=', '.join(tr(part,lang,depth+1) for part in value.split(', '))
            value=' or '.join(tr(part,lang,depth+1) for part in value.split(' or '))
            values[key]=value
    return values


def tr(text, lang=None, _depth=0):
    """Translate known copy only, using bounded full matches, never eval.

    Translated captions are display data only. Original option values and input
    buffers are owned by the unchanged prompt implementation.
    """
    lang = language() if lang is None else lang
    text = str(text)
    if _depth>4 or len(text)>16384:
        return text
    entry=CATALOGUE.get(text)
    if entry is not None:
        return ALIASES.get(text,text) if lang=='en' else entry.get(lang,text)
    # Handle certificate presentation wrappers BEFORE greedy metadata fields.
    # The numeric prefix is not an option token and must remain unchanged.
    number=re.fullmatch(r'([0-9]+\) )(الاسم .+|Name .+)',text,flags=re.DOTALL)
    if number:
        return number.group(1)+tr(number.group(2),lang,_depth+1)
    suffix=' | غير قابلة للاختيار: هوية غير مؤكدة'
    if text.endswith(suffix):
        translated=tr(suffix,lang,_depth+1)
        if not translated.startswith(' | '):
            translated=' | '+translated
        return tr(text[:-len(suffix)],lang,_depth+1)+translated
    for _,source,pattern in TEMPLATES:
        match=pattern.fullmatch(text)
        if match:
            values=_nested(source,match.groupdict(),lang,_depth)
            template=ALIASES.get(source,source) if lang=='en' else CATALOGUE[source].get(lang,source)
            return template.format_map(values)
    if '\n' in text:
        return '\n'.join(tr(part,lang,_depth+1) for part in text.split('\n'))
    return text
