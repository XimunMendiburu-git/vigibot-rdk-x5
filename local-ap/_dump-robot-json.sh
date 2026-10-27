#!/usr/bin/env bash
python3 - <<'PY'
import json
from pathlib import Path
p = Path("/usr/local/vigiclient/robot.json")
d = json.loads(p.read_text())
print("top keys", list(d.keys()))
outs = d.get("OUTPUTS")
if outs is None and "HARDWARE" in d:
    outs = d["HARDWARE"].get("OUTPUTS")
print("n outs", len(outs or []))
for o in outs or []:
    print("---", o.get("NAME"), "type=", o.get("TYPE"), "gpio=", o.get("GPIOS"))
    for k in ("INS", "OUTS", "MIN", "MAX", "BACKSLASH", "COMMANDS16", "GAINS16", "COMMANDS8", "GAINS8"):
        if k in o:
            print(f"  {k}:", o[k])
PY
