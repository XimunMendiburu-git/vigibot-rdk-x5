echo === robot etc ===
python3 - <<'PY'
import json
from pathlib import Path
for p in ["/etc/vigibot/robot.json","/usr/local/vigiclient/robot.json"]:
  path=Path(p)
  print(p, path.exists(), path.stat().st_size if path.exists() else 0)
  if path.exists():
    print(path.read_text()[:800])
PY
echo === sys cameras ===
python3 - <<'PY'
import json
d=json.load(open("/usr/local/vigiclient/sys.json"))
print("keys", list(d)[:30])
for k,v in d.items():
  if "CAM" in k.upper() or "ROT" in k.upper() or "DIFF" in k.upper() or "VIDEO" in k.upper():
    print(k, "=", v)
PY
echo === enc ===
pgrep -af 'vigi-encode|vigi-boot' | head -20
echo === logs rot ===
grep -iE 'rotat|flip|180|CAMERA|diffusion' /var/log/vigiclient.log 2>/dev/null | tail -30
