#!/usr/bin/env python3
import pathlib
d = pathlib.Path(__file__).parent
txt = (d / "domains.txt").read_text()
esc = txt.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
(d / "domains.inc").write_text('static const char *const kMirsaAdDefaultDomains = "' + esc + '";\n')
