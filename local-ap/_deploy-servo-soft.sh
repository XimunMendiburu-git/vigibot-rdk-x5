#!/usr/bin/env bash
set -euo pipefail
cp /tmp/control.js /usr/local/vigiclient/local-ap/static/control.js
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py
mkdir -p /usr/local/vigiclient/systemd/vigiclient.service.d 2>/dev/null || true
# Drop-in used by board install path
DROP_IN_DIR="/etc/systemd/system/vigiclient.service.d"
mkdir -p "$DROP_IN_DIR"
if [[ -f /tmp/encode.conf ]]; then
  cp /tmp/encode.conf "$DROP_IN_DIR/encode.conf"
fi
# Park servos mid-range so nothing stays jammed at an end-stop.
python3 - <<'PY'
import socket, time
try:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(1)
    s.connect("/run/vigi-gpio.sock")
    for bcm in (5, 6, 7, 8):
        s.sendall(f"servo {bcm} 1500\n".encode())
    time.sleep(0.2)
    s.close()
    print("servos centered 1500us")
except Exception as e:
    print("center skip:", e)
PY
systemctl daemon-reload
systemctl restart vigi-portal
# Restart vigiclient to pick up servo hyst env (brief video blip).
systemctl restart vigiclient
sleep 3
systemctl is-active vigi-portal vigiclient
grep -n 'LOOK_GAIN\|LOOK_LIMIT\|1100\|1900\|SERVO_HOLD' \
  /usr/local/vigiclient/local-ap/static/control.js \
  /usr/local/vigiclient/local-ap/vigi-portal.py \
  "$DROP_IN_DIR/encode.conf" 2>/dev/null | head -20
