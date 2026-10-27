#!/usr/bin/env bash
echo === robot etc ===
python3 - <<'PY'
import json
from pathlib import Path
for p in ["/etc/vigibot/robot.json","/usr/local/vigiclient/robot.json"]:
  path=Path(p)
  print(p, path.exists(), path.stat().st_size if path.exists() else 0)
  if path.exists():
    print(path.read_text()[:1200])
    print("---")
PY
echo === sys interesting ===
python3 - <<'PY'
import json
d=json.load(open("/usr/local/vigiclient/sys.json"))
for k,v in d.items():
  ks=k.upper()
  if any(x in ks for x in ("CAM","ROT","DIFF","VIDEO","CMD","SOURCE")):
    print(k, "=", v)
PY
echo === enc ===
pgrep -af 'vigi-encode|vigi-boot' | grep -v pgrep | head -20
echo === log ===
grep -iE 'rotat|flip|180|CAMERA|diffusion|SOURCE' /var/log/vigiclient.log 2>/dev/null | tail -40
