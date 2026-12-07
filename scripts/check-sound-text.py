#!/usr/bin/env python3
# Static check: every SigningSoundText key has 5 languages, none overly long for narrow layouts, digits spaced from Arabic letters.
import re,sys
src=open('ios-app/Apps/SigningSoundText.swift',encoding='utf8').read()
bad=0
for m in re.finditer(r'\.(\w+): \[(.*?)\],\n',src):
    parts=re.findall(r'"((?:[^"\\]|\\.)*)"',m.group(2))
    if len(parts)!=5: print('lang count',m.group(1),len(parts)); bad+=1; continue
    if re.search(r'[\u0600-\u06FF]\d|\d[\u0600-\u06FF]',parts[1]) or re.search(r'[\u0600-\u06FF]\d|\d[\u0600-\u06FF]',parts[4]): print('digit spacing',m.group(1)); bad+=1
    for i,t in enumerate(parts):
        if len(t)>260: print('too long',m.group(1),i); bad+=1
sys.exit(1 if bad else 0)
