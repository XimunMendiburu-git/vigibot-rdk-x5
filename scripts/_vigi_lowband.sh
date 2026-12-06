#!/usr/bin/env bash
# Ultra-low bandwidth Vigibot profile for phone hotspot uplink.
set -eu
TARGET=/usr/local/vigiclient

# 320x240 @ 5 fps @ ~100 kbps — survives weak tether/hotspot.
cat >/etc/systemd/system/vigiclient.service.d/lowband.conf <<'EOF'
[Service]
Environment=VIGI_ENCODE_W=320
Environment=VIGI_ENCODE_H=240
Environment=VIGI_ENCODE_FPS=5
Environment=VIGI_ENCODE_BR=100000
Environment=VIGI_MONO_ENCODE_W=320
Environment=VIGI_MONO_ENCODE_H=240
Environment=VIGI_MONO_ENCODE_FPS=5
Environment=VIGI_MONO_ENCODE_BR=100000
Environment=VIGI_X264_PRESET=ultrafast
Environment=VIGI_ROTATE=0
EOF

cat >/run/vigi-camera.env <<'EOF'
VIGI_CAM_KIND=mono
VIGI_CAM_SENSOR=imx219
VIGI_CAM_STACK=mono
VIGI_ENCODE_W=320
VIGI_ENCODE_H=240
VIGI_ENCODE_FPS=5
VIGI_ENCODE_BR=100000
VIGI_X264_PRESET=ultrafast
EOF

python3 - <<'PY'
import json
from pathlib import Path
for p in [Path("/etc/vigibot/robot.json"), Path("/usr/local/vigiclient/robot.json")]:
    d = json.loads(p.read_text()) if p.exists() else {}
    d["NAME"] = d.get("NAME") or "ximunAirbot"
    d["PASSWORD"] = d.get("PASSWORD") or "AirbotP7x5"
    d["CAMERAS"] = [
        {"TYPE":"","SOURCE":0,"WIDTH":320,"HEIGHT":240,"FPS":5,"BITRATE":100000},
        {"TYPE":"","SOURCE":1,"WIDTH":320,"HEIGHT":240,"FPS":5,"BITRATE":100000},
    ]
    p.write_text(json.dumps(d, indent=1)+"\n")
    print("cameras", p, d["CAMERAS"][0])
PY

# Hard-cap wrapper so cloud 640x480@30/1.5M cannot win.
python3 - <<'PY'
from pathlib import Path
p = Path("/usr/local/vigiclient/vigi-encode-rdk.sh")
t = p.read_text()
needle = "# Soft ceiling from detect profile"
inject = '''# Hard low-band ceiling (phone hotspot)
if [[ "${VIGI_ENCODE_W:-320}" -lt "$W" ]]; then W="${VIGI_ENCODE_W:-320}"; fi
if [[ "${VIGI_ENCODE_H:-240}" -lt "$H" ]]; then H="${VIGI_ENCODE_H:-240}"; fi
if [[ "${VIGI_ENCODE_FPS:-5}" -lt "$FPS" ]]; then FPS="${VIGI_ENCODE_FPS:-5}"; fi
if [[ "${VIGI_ENCODE_BR:-100000}" -lt "$BR" ]]; then BR="${VIGI_ENCODE_BR:-100000}"; fi
# never exceed low-band absolute max
[[ "$W" -gt 320 ]] && W=320
[[ "$H" -gt 240 ]] && H=240
[[ "$FPS" -gt 5 ]] && FPS=5
[[ "$BR" -gt 120000 ]] && BR=120000
'''
if "Hard low-band ceiling" not in t:
    # insert before soft ceiling block
    if needle in t:
        t = t.replace(needle, inject + "\n" + needle, 1)
    else:
        t = t.replace('echo "vigi-encode-rdk:', inject + '\necho "vigi-encode-rdk:', 1)
    p.write_text(t.replace("\r\n","\n"))
    print("wrapper patched")
else:
    print("wrapper already patched")
PY

# Disable updater
rm -f /etc/cron.d/vigicron || true
chmod a-x "$TARGET/vigiupdate.sh" 2>/dev/null || true
[[ -f $TARGET/vigicron ]] && mv -f "$TARGET/vigicron" "$TARGET/vigicron.disabled" || true

systemctl daemon-reload
pkill -9 -f vigi-encode-x264 2>/dev/null || true
pkill -9 -f vigi-boot-video 2>/dev/null || true
: > /var/log/vigiclient.log
systemctl restart vigiclient
sleep 12
echo "=== STATUS ==="
systemctl is-active vigiclient
tail -25 /var/log/vigiclient.log
ss -tnp | grep 94.23 || echo "NO vigibot TCP"
ps aux | grep -E 'vigi-encode-x264' | grep -v grep || echo "NO ENC"
# show actual encode args
ps -eo args | grep vigi-encode-x264 | grep -v grep || true
