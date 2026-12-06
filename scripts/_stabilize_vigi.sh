#!/usr/bin/env bash
set -eu
# Disable updater that fights RDK overlay
rm -f /etc/cron.d/vigicron /etc/cron.d/vigiclient || true
if [[ -f /usr/local/vigiclient/vigicron ]]; then
  mv -f /usr/local/vigiclient/vigicron /usr/local/vigiclient/vigicron.disabled || true
fi
chmod a-x /usr/local/vigiclient/vigiupdate.sh 2>/dev/null || true

# Keep identity exact
python3 - <<'PY'
import json
from pathlib import Path
name, password = "ximunAirbot", "AirbotP7x5"
for p in [Path("/etc/vigibot/robot.json"), Path("/usr/local/vigiclient/robot.json")]:
    d = json.loads(p.read_text()) if p.exists() else {}
    d["NAME"] = name
    d["PASSWORD"] = password
    # Soft cameras for phone-hotspot uplink
    d["CAMERAS"] = [
        {"TYPE":"","SOURCE":0,"WIDTH":640,"HEIGHT":480,"FPS":8,"BITRATE":250000},
        {"TYPE":"","SOURCE":1,"WIDTH":640,"HEIGHT":480,"FPS":8,"BITRATE":250000},
    ]
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(d, indent=1) + "\n")
    print("identity", p, name, password)
PY

# Cap detect profile
cat >/run/vigi-camera.env <<'EOF'
VIGI_CAM_KIND=mono
VIGI_CAM_SENSOR=imx219
VIGI_CAM_STACK=mono
VIGI_ENCODE_W=640
VIGI_ENCODE_H=480
VIGI_ENCODE_FPS=8
VIGI_ENCODE_BR=250000
VIGI_X264_PRESET=ultrafast
EOF

pkill -9 -f vigi-encode-x264 2>/dev/null || true
: > /var/log/vigiclient.log
systemctl restart vigiclient
sleep 18
echo "=== STATUS ==="
systemctl is-active vigiclient
tail -30 /var/log/vigiclient.log
ss -tnp | grep 94.23 || echo "NO TCP to vigibot"
ps aux | grep vigi-encode-x264 | grep -v grep || echo "NO ENC"
