#!/bin/bash
set -eu
VIGI=/usr/local/vigiclient

# LF-normalize uploaded files
python3 - <<'PY'
from pathlib import Path
for n in ("rdk-airbot-vigi.js", "clientrobotpi.js"):
    p = Path("/tmp") / n
    if p.exists():
        p.write_bytes(p.read_bytes().replace(b"\r\n", b"\n").replace(b"\r", b"\n"))
        print("lf", p)
PY

cp -a /tmp/rdk-airbot-vigi.js "$VIGI/rdk-airbot-vigi.js"
cp -a /tmp/clientrobotpi.js "$VIGI/clientrobotpi.js"

mkdir -p /etc/systemd/system/vigiclient.service.d
cat >/etc/systemd/system/vigiclient.service.d/airbot.conf <<'EOF'
[Service]
Environment=AIRBOT_VIGI_MAP=1
Environment=AIRBOT_TELEOP_PORT=8015
Environment=AIRBOT_VIGI_XY_SCALE=0.035
Environment=AIRBOT_VIGI_DEADZONE=0.22
Environment=AIRBOT_VIGI_HOLD_S=0.12
Environment=AIRBOT_VIGI_X_INV=1
EOF

# ensure arm is home / idle before restart (avoid creep during boot)
curl -sS -X POST http://127.0.0.1:8015/api/twist \
  -H 'Content-Type: application/json' \
  -d '{"vx":0,"vy":0,"vz":0,"wx":0,"wy":0,"wz":0,"hold_s":0.01}' >/dev/null || true
curl -sS -X POST http://127.0.0.1:8015/api/arm \
  -H 'Content-Type: application/json' \
  -d '{"armed":false}' >/dev/null || true

systemctl daemon-reload
systemctl restart vigiclient
sleep 6
echo "=== vigi ==="
systemctl is-active vigiclient
tail -12 /var/log/vigiclient.log
echo "=== teleop ==="
curl -sS http://127.0.0.1:8015/status
echo
tr '\0' '\n' < /proc/$(pgrep -n -f 'node /usr/local/vigiclient/clientrobotpi')/environ | grep AIRBOT || true
