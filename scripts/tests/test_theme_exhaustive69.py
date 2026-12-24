#!/usr/bin/env python3
"""Linux-safe source check: every switch over MirsaTheme covers all five cases or has default."""
import re, pathlib, sys
ROOT = pathlib.Path(__file__).resolve().parents[2]
ALL = {"liquid", "classic", "skyGlass", "pearl", "onyx"}
bad = []; seen = 0
def body_end(s, i):
    d = 0
    while i < len(s):
        if s[i] == "{": d += 1
        elif s[i] == "}":
            d -= 1
            if d == 0: return i
        i += 1
    return len(s)
for f in sorted((ROOT / "ios-app").rglob("*.swift")):
    s = f.read_text(errors="replace")
    for m in re.finditer(r"\bswitch\b[^{\n]*\{", s):
        end = body_end(s, m.end() - 1)
        body = s[m.end():end]
        # Only depth-0 case labels of this switch.
        depth = 0; labels = []; has_default = False; line_start = 0
        for line in body.split("\n"):
            st = line.strip()
            if depth == 0:
                if st.startswith("default"): has_default = True
                mm = re.match(r"case\s+(.*?):", st)
                if mm: labels.append(mm.group(1))
            depth += line.count("{") - line.count("}")
        cases = set()
        for lab in labels:
            if " where " in lab: continue  # guarded case never proves coverage
            cases |= set(re.findall(r"\.(liquid|classic|skyGlass|pearl|onyx)\b", lab))
        if not cases & {"skyGlass", "pearl", "onyx"} and not (cases & ALL and {"classic", "liquid"} & cases and False):
            if not (cases & ALL) or not any(re.search(r"\.(skyGlass|pearl|onyx)\b", l) for l in labels):
                # theme switch only if it names MirsaTheme-only cases
                if not (cases & {"classic", "liquid"} and len(cases) >= 1 and "MirsaTheme" in m.group(0)): continue
        seen += 1
        if not has_default and cases != ALL:
            line = s.count("\n", 0, m.start()) + 1
            bad.append("%s:%d missing %s" % (f.relative_to(ROOT), line, sorted(ALL - cases)))
print("theme switches checked:", seen)
if bad:
    print("NON-EXHAUSTIVE:"); print("\n".join(bad)); sys.exit(1)
print("PASS")
