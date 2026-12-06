#!/usr/bin/env python3
"""Generate both native and signing UI labels from the same reviewed five-language table."""
import json,pathlib,sys
root=pathlib.Path(__file__).resolve().parents[1]
rows=json.loads((root/'live-edit/strings.json').read_text())
assert all(len(v)==5 and all(isinstance(s,str) and s for s in v) for v in rows.values())
objc='\nstatic NSString *LT(NSString *key) {\n NSDictionary *config=[NSDictionary dictionaryWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"MirsaLiveEdit" ofType:@"plist"]];\n NSString *lang=config[@"language"] ?: @"en";\n NSUInteger col=[@[@"en",@"ar",@"de",@"kmr",@"ckb"] indexOfObject:lang];if(col==NSNotFound)col=0;\n static NSDictionary *table;static dispatch_once_t once;dispatch_once(&once,^{table=@{\n'
objc+=',\n'.join('@'+json.dumps(k)+':@['+','.join('@'+json.dumps(v,ensure_ascii=False) for v in vals)+']' for k,vals in rows.items())
objc+='\n};});return table[key][col] ?: key;\n}\n'
sw='import Foundation\n\nenum LiveEditText {\n static func text(_ key: String) -> String {\n let column: Int\n switch AppLanguageStore.snapshot {\n case .english: column = 0\n case .arabic: column = 1\n case .german: column = 2\n case .kurmanji: column = 3\n case .sorani: column = 4\n }\n return values[key]?[column] ?? key\n }\n static let values: [String: [String]] = [\n'
sw+=',\n'.join(json.dumps(k)+': ['+', '.join(json.dumps(v,ensure_ascii=False) for v in vals)+']' for k,vals in rows.items())
sw+='\n ]\n}\n'
for path,text in [(root/'live-edit/Strings.inc',objc),(root/'ios-app/Apps/LiveEditText.swift',sw)]:
 if '--check' in sys.argv: assert path.read_text()==text,path
 else:path.write_text(text)
