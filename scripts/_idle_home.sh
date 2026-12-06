#!/bin/bash
set -eu
cp /home/sunrise/rdk-airbot-vigi.js /usr/local/vigiclient/rdk-airbot-vigi.js
cp /home/sunrise/ee_teleop_bridge.py /home/sunrise/vigibot-airbot/scripts/airbot/ee_teleop_bridge.py
python3 - <<'PY'
from pathlib import Path
for p in [
    Path("/usr/local/vigiclient/rdk-airbot-vigi.js"),
    Path("/home/sunrise/vigibot-airbot/scripts/airbot/ee_teleop_bridge.py"),
]:
    p.write_bytes(p.read_bytes().replace(b"\r\n", b"\n").replace(b"\r", b"\n"))
    print("lf", p)
PY
systemctl restart airbot-teleop
sleep 3
curl -sS -X POST http://127.0.0.1:8015/api/mode \
  -H 'Content-Type: application/json' \
  -d '{"mode":"manual"}' >/dev/null
curl -sS -X POST http://127.0.0.1:8015/api/pose \
  -H 'Content-Type: application/json' \
  -d '{"name":"accueil"}'
echo
sleep 3
curl -sS -X POST http://127.0.0.1:8015/api/mode \
  -H 'Content-Type: application/json' \
  -d '{"mode":"idle"}'
echo
systemctl restart vigiclient
sleep 5
echo FINAL
curl -sS http://127.0.0.1:8015/status
echo
tail -6 /var/log/vigiclient.log
