#!/bin/bash
set -eux
cp /home/sunrise/rdk-airbot-vigi.js /usr/local/vigiclient/rdk-airbot-vigi.js
cp /home/sunrise/clientrobotpi.js /usr/local/vigiclient/clientrobotpi.js
python3 - <<'PY'
from pathlib import Path
for n in ("rdk-airbot-vigi.js", "clientrobotpi.js"):
    p = Path("/usr/local/vigiclient") / n
    p.write_bytes(p.read_bytes().replace(b"\r\n", b"\n").replace(b"\r", b"\n"))
    print("lf", p)
PY

mkdir -p /etc/systemd/system/vigiclient.service.d
cat >/etc/systemd/system/vigiclient.service.d/airbot.conf <<'EOF'
[Service]
Environment=AIRBOT_VIGI_MAP=1
Environment=AIRBOT_TELEOP_PORT=8015
Environment=AIRBOT_VIGI_XY_SCALE=0.004
Environment=AIRBOT_VIGI_HOLD_S=0.18
Environment=AIRBOT_VIGI_MAX_V=0.06
Environment=AIRBOT_VIGI_X_INV=1
EOF

# stop motion + home + idle
curl -sS -X POST http://127.0.0.1:8015/api/twist \
  -H 'Content-Type: application/json' \
  -d '{"vx":0,"vy":0,"vz":0,"wx":0,"wy":0,"wz":0,"hold_s":0.01}' >/dev/null || true
curl -sS -X POST http://127.0.0.1:8015/api/mode \
  -H 'Content-Type: application/json' \
  -d '{"mode":"manual"}' >/dev/null || true
echo HOME
curl -sS -X POST http://127.0.0.1:8015/api/pose \
  -H 'Content-Type: application/json' \
  -d '{"name":"accueil"}' || true
echo
sleep 4
curl -sS -X POST http://127.0.0.1:8015/api/mode \
  -H 'Content-Type: application/json' \
  -d '{"mode":"idle"}' >/dev/null || true

systemctl daemon-reload
systemctl restart vigiclient
sleep 6
systemctl is-active vigiclient airbot-teleop
tail -8 /var/log/vigiclient.log
echo STATUS
curl -sS http://127.0.0.1:8015/status
echo
grep -n 'onCommands\|delta\|IDX_GY' /usr/local/vigiclient/rdk-airbot-vigi.js | head
grep -n 'onCommands' /usr/local/vigiclient/clientrobotpi.js | head
