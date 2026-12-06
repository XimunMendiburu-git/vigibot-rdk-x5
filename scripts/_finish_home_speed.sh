#!/usr/bin/env bash
set -euo pipefail
for f in \
  /home/sunrise/vigibot-airbot/scripts/airbot/driver.py \
  /home/sunrise/airbot/driver.py \
  /tmp/_verify_home_speed.py
do
  [ -f "$f" ] || continue
  tr -d '\r' <"$f" >"${f}.lf" && mv "${f}.lf" "$f"
done

# Restart UI so it reloads driver module (cup seek untouched).
bash /home/sunrise/start_airbot_manual_ui.sh
sleep 1.5

python3 /tmp/_verify_home_speed.py

python3 - <<'PY'
import json, urllib.request
raw = urllib.request.urlopen("http://127.0.0.1:8014/api/status", timeout=3).read()
d = json.loads(raw)
s = d.get("status", d)
print("status_limits", s.get("limits"))
print("cup", (s.get("procs") or {}).get("cup"))
PY

echo "==== cup seek ===="
pgrep -af cup_stereo_distance.py || echo "cup_seek not running"
echo "==== recent UI log ===="
tail -n 15 /tmp/airbot_manual_ui.log
