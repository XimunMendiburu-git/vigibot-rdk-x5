#!/bin/bash
set -eu
python3 - <<'PY'
from pathlib import Path
for n in ("rdk-airbot-vigi.js", "clientrobotpi.js", "_push_map_fix2.sh"):
    p = Path("/tmp") / n
    if not p.exists():
        continue
    try:
        p.chmod(0o666)
    except Exception:
        pass
    data = p.read_bytes().replace(b"\r\n", b"\n").replace(b"\r", b"\n")
    p.write_bytes(data)
    print("lf", p)
PY

cp -a /tmp/rdk-airbot-vigi.js /usr/local/vigiclient/rdk-airbot-vigi.js
cp -a /tmp/clientrobotpi.js /usr/local/vigiclient/clientrobotpi.js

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

curl -sS -X POST http://127.0.0.1:8015/api/twist \
  -H 'Content-Type: application/json' \
  -d '{"vx":0,"vy":0,"vz":0,"wx":0,"wy":0,"wz":0,"hold_s":0.01}' >/dev/null || true
curl -sS -X POST http://127.0.0.1:8015/api/pose \
  -H 'Content-Type: application/json' \
  -d '{"name":"accueil"}' >/dev/null || true
sleep 2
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
PID=$(pgrep -n -f 'node /usr/local/vigiclient/clientrobotpi' || true)
if [ -n "$PID" ]; then
  tr '\0' '\n' < /proc/$PID/environ | grep AIRBOT || true
fi
grep -n "raw stick\|CALIB\|0.035\|X_SIGN" /usr/local/vigiclient/rdk-airbot-vigi.js | head
grep -n "Raw stick" /usr/local/vigiclient/clientrobotpi.js | head
