#!/usr/bin/env bash
set -eu
AIR=/home/sunrise/vigibot-airbot
RDK=/home/sunrise/vigibot-rdk-x5
VIGI=/usr/local/vigiclient

mkdir -p "$AIR/scripts/airbot"
cp -a "$RDK/scripts/airbot/"* "$AIR/scripts/airbot/" 2>/dev/null || true
cp -a /tmp/ee_teleop_bridge.py "$AIR/scripts/airbot/ee_teleop_bridge.py" 2>/dev/null || true
cp -a /tmp/rdk-airbot-vigi.js "$VIGI/rdk-airbot-vigi.js"
cp -a /tmp/clientrobotpi.js "$VIGI/clientrobotpi.js"
cp -a /tmp/start_airbot_teleop.sh "$AIR/scripts/start_airbot_teleop.sh" 2>/dev/null || \
  cp -a "$RDK/scripts/start_airbot_teleop.sh" "$AIR/scripts/start_airbot_teleop.sh"

python3 - <<'PY'
from pathlib import Path
for p in [
    Path("/usr/local/vigiclient/rdk-airbot-vigi.js"),
    Path("/usr/local/vigiclient/clientrobotpi.js"),
    Path("/home/sunrise/vigibot-airbot/scripts/start_airbot_teleop.sh"),
    Path("/home/sunrise/vigibot-airbot/scripts/airbot/ee_teleop_bridge.py"),
]:
    if p.exists():
        p.write_bytes(p.read_bytes().replace(b"\r\n", b"\n").replace(b"\r", b"\n"))
        print("lf", p)
PY
chmod +x "$AIR/scripts/start_airbot_teleop.sh"

# systemd drop-in for Vigibot→Airbot map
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

# teleop service
cat >/etc/systemd/system/airbot-teleop.service <<'EOF'
[Unit]
Description=AIRBOT P7 EE teleop bridge for Vigibot
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=sunrise
WorkingDirectory=/home/sunrise/vigibot-airbot
Environment=PYTHONPATH=/home/sunrise/vigibot-airbot/scripts:/home/sunrise/vigibot-airbot/third_party:/home/sunrise/.local/lib/python3.10/site-packages
Environment=AIRBOT_HOST=192.168.25.201
Environment=AIRBOT_PORT=50071
Environment=AIRBOT_DRY_RUN=0
Environment=AIRBOT_FORCE_LIVE=1
Environment=AIRBOT_TELEOP_PORT=8015
Environment=AIRBOT_TELEOP_HZ=15
Environment=AIRBOT_TELEOP_SCALE=1
ExecStart=/usr/bin/python3 -u /home/sunrise/vigibot-airbot/scripts/airbot/ee_teleop_bridge.py
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable airbot-teleop
systemctl restart airbot-teleop
sleep 2
systemctl restart vigiclient
sleep 8

echo "=== teleop ==="
systemctl is-active airbot-teleop || true
curl -sS --max-time 2 http://127.0.0.1:8015/status || echo "status fail"
echo
echo "=== vigi ==="
systemctl is-active vigiclient
tail -8 /var/log/vigiclient.log
echo "=== arm ping ==="
ping -c 1 -W 1 192.168.25.201 || true
