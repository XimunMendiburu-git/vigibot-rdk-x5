#!/usr/bin/env bash
set -euo pipefail
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py
cp /tmp/control.js /usr/local/vigiclient/local-ap/static/control.js
cp /tmp/vigi-portal.service /etc/systemd/system/vigi-portal.service
systemctl daemon-reload
systemctl restart vigi-portal
sleep 1
# Portal must never own the helper; recreate sock via vigiclient if missing.
if [[ ! -S /run/vigi-gpio.sock ]]; then
  echo "sock missing after portal restart — recycling vigiclient helper"
  pkill -x rdk-gpio-helper || true
  systemctl restart vigiclient
  for i in $(seq 1 40); do
    [[ -S /run/vigi-gpio.sock ]] && break
    sleep 0.15
  done
fi
echo "=== sock ==="
ls -l /run/vigi-gpio.sock
echo "=== helpers ==="
pgrep -a rdk-gpio-helper || true
systemctl is-active vigiclient vigi-portal
python3 - <<'PY'
import json, urllib.request, time, os
print("sock", os.path.exists("/run/vigi-gpio.sock"))

def post(d):
    req = urllib.request.Request(
        "http://127.0.0.1/api/drive",
        data=json.dumps(d).encode(),
        headers={"Content-Type": "application/json"},
    )
    print(urllib.request.urlopen(req, timeout=3).read().decode())

post({"drive": 40, "turn": 0, "buzzer": False, "servos_on": True})
time.sleep(0.8)
post({"drive": 0, "turn": 0, "buzzer": False, "servos_on": True})
print("drive test done")
PY
