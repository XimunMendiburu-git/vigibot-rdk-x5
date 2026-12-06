#!/usr/bin/env bash
# Bootstrap Vigibot client on RDK X5 for Airbot bring-up.
set -euo pipefail

NAME="${VIGI_ROBOT_NAME:-ximunAirbot}"
PASS="${VIGI_ROBOT_PASS:-AirbotP7x5}"
REPO="${REPO:-/home/sunrise/vigibot-rdk-x5}"
TARGET=/usr/local/vigiclient

echo "[1] apt nodejs + deps"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq nodejs npm git wget curl ca-certificates \
  build-essential python3 pkg-config libx264-dev 2>/dev/null \
  || apt-get install -y -qq nodejs npm git wget curl ca-certificates build-essential python3

echo "node=$(command -v node) $(node -v 2>/dev/null || true)"

echo "[2] official vigiclient base (if missing)"
mkdir -p "$TARGET" /etc/vigibot
if [[ ! -f "$TARGET/trame.js" ]]; then
  cd /tmp
  rm -rf vigiclient-src
  if git clone --depth 1 https://github.com/vigibot/vigiclient.git vigiclient-src; then
    cp -a vigiclient-src/* "$TARGET/" || true
  else
    wget -q -O /tmp/vigi-install.sh https://www.vigibot.com/vigiclient/install.sh || true
    echo "WARN: clone failed — will overlay repo files only"
  fi
fi

echo "[3] overlay RDK adaptations from repo"
if [[ -d "$REPO/vigiclient" ]]; then
  cp -a "$REPO"/vigiclient/* "$TARGET/" || true
fi
if [[ -f "$REPO/config/sys.json.example" && ! -f "$TARGET/sys.json" ]]; then
  cp "$REPO/config/sys.json.example" "$TARGET/sys.json"
fi
# Ensure CMDDIFFUSION uses RDK encoder wrapper
python3 - <<'PY'
import json
from pathlib import Path
p = Path("/usr/local/vigiclient/sys.json")
if not p.exists():
    data = {
        "SERVERS": ["https://www.vigibot.com"],
        "CMDDIFFUSION": [
            ["/usr/local/vigiclient/vigi-encode-rdk.sh ", "WIDTH ", "HEIGHT ", "FPS ", "BITRATE ", "ROTATE"],
            ["/usr/local/vigiclient/vigi-encode-yolo.sh ", "WIDTH ", "HEIGHT ", "FPS ", "BITRATE ", "ROTATE"],
        ],
        "PORTVIDEO": 8043,
    }
else:
    data = json.loads(p.read_text())
data.setdefault("SERVERS", ["https://www.vigibot.com"])
data["CMDDIFFUSION"] = [
    ["/usr/local/vigiclient/vigi-encode-rdk.sh ", "WIDTH ", "HEIGHT ", "FPS ", "BITRATE ", "ROTATE"],
    ["/usr/local/vigiclient/vigi-encode-yolo.sh ", "WIDTH ", "HEIGHT ", "FPS ", "BITRATE ", "ROTATE"],
]
data.setdefault("PORTVIDEO", 8043)
p.write_text(json.dumps(data, indent=1) + "\n")
print("sys.json OK")
PY

echo "[4] robot identity $NAME"
python3 - <<PY
import json
from pathlib import Path
name = "$NAME"
password = "$PASS"
cfg = {
  "NAME": name,
  "PASSWORD": password,
  "CAMERAS": [
    {"TYPE": "", "SOURCE": 0, "WIDTH": 640, "HEIGHT": 480, "FPS": 15, "BITRATE": 700000},
    {"TYPE": "", "SOURCE": 1, "WIDTH": 640, "HEIGHT": 480, "FPS": 10, "BITRATE": 700000},
  ],
  "WLANDEVICE": 0,
  "PLAYBACKDEVICE": 1,
  "RECORDINGDEVICE": 0,
  "OUTPUTS": [],
  "HARDWARE": [],
}
# Prefer existing hardware map if present in example
ex = Path("$REPO/config/robot.json.example")
if ex.exists():
    try:
        d = json.loads(ex.read_text())
        for k in ("OUTPUTS", "HARDWARE", "CAMERAS"):
            if k in d:
                cfg[k] = d[k]
        cfg["NAME"] = name
        cfg["PASSWORD"] = password
    except Exception as e:
        print("example merge skip", e)
text = json.dumps(cfg, indent=1) + "\n"
Path("/etc/vigibot/robot.json").write_text(text)
Path("$TARGET/robot.json").write_text(text)
# clientrobotpi.js requires /etc/vigibot/robot.json
print("robot.json written", name)
PY
ln -sfn /etc/vigibot/robot.json "$TARGET/robot.json" 2>/dev/null || true

echo "[5] npm deps"
cd "$TARGET"
# Prefer production deps; ignore scripts that need Pi-only tools
npm install --omit=dev --no-audit --no-fund 2>&1 | tail -20 || \
  npm install socket.io-client stream-split gps serialport --no-audit --no-fund 2>&1 | tail -20

echo "[6] systemd unit"
if [[ -f "$REPO/systemd/vigiclient.service" ]]; then
  cp "$REPO/systemd/vigiclient.service" /etc/systemd/system/vigiclient.service
else
  cat >/etc/systemd/system/vigiclient.service <<'EOF'
[Unit]
Description=Vigibot Client Service (RDK X5)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
Group=root
WorkingDirectory=/usr/local/vigiclient
Environment=VIGI_USE_FFMPEG=1
Environment=LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib
ExecStart=/usr/bin/node /usr/local/vigiclient/clientrobotpi.js
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF
fi
mkdir -p /etc/systemd/system/vigiclient.service.d
if [[ -f "$REPO/systemd/vigiclient.service.d/encode.conf" ]]; then
  cp "$REPO/systemd/vigiclient.service.d/encode.conf" /etc/systemd/system/vigiclient.service.d/encode.conf
fi
systemctl daemon-reload
systemctl enable vigiclient

echo "[7] try build x264 encoder if headers present"
INC=""
for d in /home/sunrise/x5-hobot-spdev/src/include /opt/hobot/include /usr/include; do
  [[ -d "$d" ]] && INC="$d" && break
done
if command -v g++ >/dev/null && [[ -f "$TARGET/vigi-encode-x264.cpp" ]]; then
  if g++ -O2 -std=c++17 "$TARGET/vigi-encode-x264.cpp" -o "$TARGET/vigi-encode-x264" \
      ${INC:+-I"$INC"} -I"$TARGET" -lx264 -lpthread 2>/tmp/vigi-enc-build.log; then
    chmod +x "$TARGET/vigi-encode-x264"
    echo "built vigi-encode-x264"
  elif g++ -O2 -std=c++17 "$TARGET/vigi-encode-x264.cpp" -o "$TARGET/vigi-encode-x264" \
      ${INC:+-I"$INC"} -I"$TARGET" -lx264 -lspcdev -lpthread 2>>/tmp/vigi-enc-build.log; then
    chmod +x "$TARGET/vigi-encode-x264"
    echo "built vigi-encode-x264 (+spcdev)"
  else
    echo "WARN encoder build failed — see /tmp/vigi-enc-build.log"
    tail -20 /tmp/vigi-enc-build.log || true
  fi
fi

chmod +x "$TARGET"/*.sh 2>/dev/null || true

echo "[8] restart vigiclient"
# Free CSI from mouth/cup ROS stacks that hog the sensor
pkill -f mouth_open_alert.py 2>/dev/null || true
pkill -f cup_stereo_distance.py 2>/dev/null || true
systemctl restart vigiclient || (cd "$TARGET" && nohup node clientrobotpi.js >/var/log/vigiclient.log 2>&1 &)
sleep 3
systemctl is-active vigiclient 2>/dev/null || true
ps aux | grep -E 'clientrobotpi|vigi-encode' | grep -v grep | head
echo "DONE NAME=$NAME PASS=$PASS"
