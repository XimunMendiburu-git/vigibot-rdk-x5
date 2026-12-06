#!/usr/bin/env bash
set -eu
TARGET=/usr/local/vigiclient
REPO=/home/sunrise/vigibot-rdk-x5

cp -a "$REPO"/vigiclient/rdk-serialport.js "$TARGET/"
cp -a "$REPO"/vigiclient/rdk-ina219.js "$TARGET/"
# Re-apply RDK client overlay (official clone may have overwritten)
cp -a "$REPO"/vigiclient/clientrobotpi.js "$TARGET/"
cp -a "$REPO"/vigiclient/rdk-pigpio.js "$TARGET/"
cp -a "$REPO"/vigiclient/rdk-i2c-bus.js "$TARGET/"
cp -a "$REPO"/vigiclient/rdk-pca9685.js "$TARGET/"

cd "$TARGET"
if [[ -f node_modules.tar.gz ]]; then
  echo "extract node_modules.tar.gz"
  tar xzf node_modules.tar.gz
fi
# Ensure minimal deps even if tar incomplete
npm install --no-audit --no-fund --ignore-scripts socket.io-client stream-split gps 2>&1 | tail -15 || true

# Identity
python3 - <<'PY'
import json
from pathlib import Path
name, password = "ximunAirbot", "AirbotP7x5"
for p in [Path("/etc/vigibot/robot.json"), Path("/usr/local/vigiclient/robot.json")]:
    d = {}
    if p.exists():
        try:
            d = json.loads(p.read_text())
        except Exception:
            d = {}
    d["NAME"] = name
    d["PASSWORD"] = password
    d.setdefault("CAMERAS", [
        {"TYPE":"","SOURCE":0,"WIDTH":640,"HEIGHT":480,"FPS":15,"BITRATE":700000},
        {"TYPE":"","SOURCE":1,"WIDTH":640,"HEIGHT":480,"FPS":10,"BITRATE":700000},
    ])
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(d, indent=1)+"\n")
    print("wrote", p, name)
PY

# sys.json CMDDIFFUSION
python3 - <<'PY'
import json
from pathlib import Path
p = Path("/usr/local/vigiclient/sys.json")
data = json.loads(p.read_text()) if p.exists() else {}
data["SERVERS"] = ["https://www.vigibot.com"]
data["CMDDIFFUSION"] = [
  ["/usr/local/vigiclient/vigi-encode-rdk.sh ","WIDTH ","HEIGHT ","FPS ","BITRATE ","ROTATE"],
  ["/usr/local/vigiclient/vigi-encode-yolo.sh ","WIDTH ","HEIGHT ","FPS ","BITRATE ","ROTATE"],
]
data.setdefault("PORTVIDEO", 8043)
p.write_text(json.dumps(data, indent=1)+"\n")
print("sys.json ok")
PY

# systemd
cp "$REPO/systemd/vigiclient.service" /etc/systemd/system/vigiclient.service
mkdir -p /etc/systemd/system/vigiclient.service.d
cp "$REPO/systemd/vigiclient.service.d/encode.conf" /etc/systemd/system/vigiclient.service.d/encode.conf
systemctl daemon-reload
systemctl enable vigiclient

# Try build encoder
chmod +x "$TARGET"/*.sh || true
if [[ -x "$TARGET/rebuild-x264-on-board.sh" ]]; then
  bash "$TARGET/rebuild-x264-on-board.sh" 2>&1 | tail -30 || true
fi
if [[ ! -x "$TARGET/vigi-encode-x264" ]]; then
  # ffmpeg fallback encoder wrapper already in vigi-encode-rdk.sh when binary missing
  echo "encoder binary missing — wrapper may use ffmpeg"
fi

# Free cameras lightly
pkill -f mouth_open_alert.py 2>/dev/null || true
pkill -f cup_stereo_distance.py 2>/dev/null || true

systemctl restart vigiclient
sleep 4
systemctl is-active vigiclient || true
journalctl -u vigiclient -n 40 --no-pager || tail -40 /var/log/vigiclient.log || true
ps aux | grep -E 'clientrobotpi|vigi-encode' | grep -v grep | head
echo "DONE ximunAirbot / AirbotP7x5"
