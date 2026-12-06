#!/usr/bin/env bash
set -eu
TARGET=/usr/local/vigiclient
REPO=/home/sunrise/vigibot-rdk-x5

# Install gemini encoder
python3 - <<'PY'
from pathlib import Path
src = Path("/home/sunrise/vigibot-rdk-x5/vigiclient/vigi-encode-gemini.sh")
# also accept uploaded /tmp copy
for p in [src, Path("/tmp/vigi-encode-gemini.sh")]:
    if p.exists():
        data = p.read_bytes().replace(b"\r\n", b"\n").replace(b"\r", b"\n")
        Path("/usr/local/vigiclient/vigi-encode-gemini.sh").write_bytes(data)
        print("installed from", p)
        break
else:
    raise SystemExit("gemini encoder script missing")
PY
chmod +x "$TARGET/vigi-encode-gemini.sh"

# Make source-0 wrapper prefer Gemini UVC (no working CSI on this board)
cat >"$TARGET/vigi-encode-rdk.sh" <<'EOF'
#!/usr/bin/env bash
# Source 0: prefer Orbbec Gemini UVC when present; else legacy SP/CSI x264.
set -eu
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}
export VIGI_PORT="${VIGI_PORT:-8043}"

W="${1:-320}"; H="${2:-240}"; FPS="${3:-5}"; BR="${4:-100000}"; ROT="${5:-0}"
# Hard low-band
[[ "$W" -gt 320 ]] && W=320
[[ "$H" -gt 240 ]] && H=240
# Gemini supports 6 fps discrete at 320x240
[[ "$FPS" -gt 6 ]] && FPS=6
[[ "$FPS" -lt 6 ]] && FPS=6
[[ "$BR" -gt 120000 ]] && BR=100000

if [[ -e /dev/video6 ]]; then
  export VIGI_ENCODE_W="$W" VIGI_ENCODE_H="$H" VIGI_ENCODE_FPS="$FPS" VIGI_ENCODE_BR="$BR"
  export VIGI_GEMINI_DEV=/dev/video6 VIGI_GEMINI_IN_FMT=mjpeg
  exec /usr/local/vigiclient/vigi-encode-gemini.sh "$W" "$H" "$FPS" "$BR"
fi

BIN=/usr/local/vigiclient/vigi-encode-x264
if [[ -x "$BIN" ]]; then
  exec "$BIN" "$W" "$H" "$FPS" "$BR" "$ROT"
fi
echo "no camera backend" >&2
exit 1
EOF
chmod +x "$TARGET/vigi-encode-rdk.sh"

# Camera env
cat >/run/vigi-camera.env <<'EOF'
VIGI_CAM_KIND=gemini
VIGI_CAM_SENSOR=gemini335
VIGI_ENCODE_W=320
VIGI_ENCODE_H=240
VIGI_ENCODE_FPS=6
VIGI_ENCODE_BR=100000
VIGI_X264_PRESET=ultrafast
VIGI_GEMINI_DEV=/dev/video6
EOF

# systemd lowband already may exist; refresh
cat >/etc/systemd/system/vigiclient.service.d/lowband.conf <<'EOF'
[Service]
Environment=VIGI_ENCODE_W=320
Environment=VIGI_ENCODE_H=240
Environment=VIGI_ENCODE_FPS=6
Environment=VIGI_ENCODE_BR=100000
Environment=VIGI_GEMINI_DEV=/dev/video6
Environment=VIGI_X264_PRESET=ultrafast
EOF

pkill -9 -f vigi-encode-x264 2>/dev/null || true
pkill -9 -f vigi-encode-gemini 2>/dev/null || true
pkill -9 -f 'ffmpeg.*video6' 2>/dev/null || true
pkill -9 -f vigi-boot-video 2>/dev/null || true

systemctl daemon-reload
: > /var/log/vigiclient.log
systemctl restart vigiclient
sleep 12
echo "=== STATUS ==="
systemctl is-active vigiclient
ps aux | grep -E 'ffmpeg|vigi-encode|clientrobot' | grep -v grep || true
ss -tnp | grep -E '94.23|8043' || true
tail -20 /var/log/vigiclient.log
