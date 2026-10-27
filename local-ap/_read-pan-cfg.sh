#!/usr/bin/env bash
set -euo pipefail
python3 <<'PY'
import json
from pathlib import Path
for p in [
    Path("/usr/local/vigiclient/robot.json"),
    Path("/etc/vigiclient/robot.json"),
    Path.home() / "robot.json",
]:
    if p.is_file():
        print("===", p)
        d = json.loads(p.read_text())
        outs = d.get("OUTPUTS") or d.get("HARDWARE", {}).get("OUTPUTS") or []
        if not outs and isinstance(d.get("TX"), dict):
            print("keys", list(d.keys())[:20])
        for o in outs:
            g = o.get("GPIOS")
            if g in ([5], [6], [7], [8]) or "an" in o.get("NAME","").lower() or "ilt" in o.get("NAME","").lower() or "rip" in o.get("NAME","").lower() or "law" in o.get("NAME","").lower():
                print(json.dumps(o, indent=2))
PY
# also dump helper stderr for hold breaks if any
journalctl -u vigiclient -n 40 --no-pager 2>/dev/null | tail -20 || true
