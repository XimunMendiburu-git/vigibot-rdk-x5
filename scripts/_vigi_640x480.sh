#!/usr/bin/env bash
# Raise Vigibot video to 640x480 @ ~8fps / ~350kbps (Gemini UVC).
set -eu
TARGET=/usr/local/vigiclient

# Allow 640 in wrappers
cat >"$TARGET/vigi-encode-rdk.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}
export VIGI_PORT="${VIGI_PORT:-8043}"

W="${1:-640}"; H="${2:-480}"; FPS="${3:-8}"; BR="${4:-350000}"; ROT="${5:-0}"
# Soft caps for hotspot (still usable)
[[ "$W" -gt 640 ]] && W=640
[[ "$H" -gt 480 ]] && H=480
# Gemini discrete: 6/10/15… — pick nearest supported
if [[ "$FPS" -lt 6 ]]; then FPS=6; elif [[ "$FPS" -lt 10 ]]; then FPS=6; else FPS=10; fi
[[ "$BR" -gt 500000 ]] && BR=350000
[[ "$BR" -lt 150000 ]] && BR=350000

if [[ -e /dev/video6 ]]; then
  export VIGI_ENCODE_W="$W" VIGI_ENCODE_H="$H" VIGI_ENCODE_FPS="$FPS" VIGI_ENCODE_BR="$BR"
  export VIGI_GEMINI_DEV=/dev/video6 VIGI_GEMINI_IN_FMT=mjpeg
  exec /usr/local/vigiclient/vigi-encode-gemini.sh "$W" "$H" "$FPS" "$BR"
fi

BIN=/usr/local/vigiclient/vigi-encode-x264
[[ -x "$BIN" ]] && exec "$BIN" "$W" "$H" "$FPS" "$BR" "$ROT"
echo "no camera backend" >&2
exit 1
EOF
chmod +x "$TARGET/vigi-encode-rdk.sh"

# Update gemini script caps (remove 320 hard lock)
python3 - <<'PY'
from pathlib import Path
p = Path("/usr/local/vigiclient/vigi-encode-gemini.sh")
t = p.read_text().replace("\r\n", "\n")
# Replace hard low-band block if present
import re
t2 = re.sub(
    r"# Hard low-band caps.*?\[\[ \"\$BR\" -gt 150000 \]\] && BR=100000\n",
    """# Caps for hotspot uplink (640x480 allowed)
[[ "$W" -gt 640 ]] && W=640
[[ "$H" -gt 480 ]] && H=480
if [[ "$FPS" -lt 6 ]]; then FPS=6; elif [[ "$FPS" -gt 10 ]]; then FPS=10; fi
[[ "$BR" -gt 500000 ]] && BR=350000
""",
    t,
    count=1,
    flags=re.S,
)
if t2 == t:
    # fallback: rewrite file from known good template markers
    pass
p.write_text(t2)
print("gemini script updated")
PY

# Rewrite gemini encoder cleanly for 640
cat >"$TARGET/vigi-encode-gemini.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}

DEV="${VIGI_GEMINI_DEV:-/dev/video6}"
PORT="${VIGI_PORT:-8043}"
W="${1:-${VIGI_ENCODE_W:-640}}"
H="${2:-${VIGI_ENCODE_H:-480}}"
FPS="${3:-${VIGI_ENCODE_FPS:-6}}"
BR="${4:-${VIGI_ENCODE_BR:-350000}}"

[[ "$W" -gt 640 ]] && W=640
[[ "$H" -gt 480 ]] && H=480
# Discrete rates on Gemini: 6 or 10 preferred
if [[ "$FPS" -le 6 ]]; then FPS=6; else FPS=10; fi
[[ "$BR" -gt 500000 ]] && BR=350000
[[ "$BR" -lt 200000 ]] && BR=350000

LOCK=/run/vigi-encode-gemini.lock
exec 9>"$LOCK"
if ! flock -n 9; then
  echo "gemini encoder already holding $LOCK" >&2
  exit 0
fi
[[ -e "$DEV" ]] || { echo "missing $DEV" >&2; exit 1; }

echo "vigi-encode-gemini: ${DEV} ${W}x${H}@${FPS} br=$BR -> :$PORT" >&2
IN_FMT="${VIGI_GEMINI_IN_FMT:-mjpeg}"

cleanup() { [[ -n "${pid:-}" ]] && kill "$pid" 2>/dev/null || true; exit 0; }
trap cleanup TERM INT

while true; do
  if ! ss -ltn | grep -q ":${PORT} "; then sleep 1; continue; fi
  ffmpeg -hide_banner -loglevel warning \
    -f v4l2 -input_format "$IN_FMT" -video_size "${W}x${H}" -framerate "$FPS" -i "$DEV" \
    -an -c:v libx264 -profile:v baseline -level 3.1 -pix_fmt yuv420p \
    -preset ultrafast -tune zerolatency \
    -b:v "$BR" -maxrate "$BR" -bufsize "$((BR / 2))" \
    -g "$FPS" -keyint_min "$FPS" -bf 0 -sc_threshold 0 \
    -x264-params "annexb=1:repeat-headers=1:aud=0" \
    -f h264 "tcp://127.0.0.1:${PORT}?tcp_nodelay=1" &
  pid=$!
  wait "$pid" || true
  pid=""
  echo "gemini ffmpeg exited, retry in 2s" >&2
  sleep 2
done
EOF
chmod +x "$TARGET/vigi-encode-gemini.sh"

# Valid local robot.json cameras (640x480 — 640x420 not a Gemini mode)
python3 - <<'PY'
import json
from pathlib import Path
cam = {"TYPE":"","SOURCE":0,"WIDTH":640,"HEIGHT":480,"FPS":6,"BITRATE":350000,
       "ROTATE":0,"BRIGHTNESS":50,"CONTRAST":50,"BRIGHTNESSBOOST":0,"CONTRASTBOOST":0}
cam1 = dict(cam); cam1["SOURCE"]=1
for p in [Path("/etc/vigibot/robot.json"), Path("/usr/local/vigiclient/robot.json")]:
    d = json.loads(p.read_text()) if p.exists() else {}
    d["NAME"] = d.get("NAME") or "ximunAirbot"
    d["PASSWORD"] = d.get("PASSWORD") or "AirbotP7x5"
    d["CAMERAS"] = [cam, cam1]
    # Keep OUTPUTS if present; empty HARDWARE is ok locally (cloud pushes hard)
    p.write_text(json.dumps(d, indent=1) + "\n")
    print("wrote", p, "640x480")
PY

cat >/run/vigi-camera.env <<'EOF'
VIGI_CAM_KIND=gemini
VIGI_CAM_SENSOR=gemini335
VIGI_ENCODE_W=640
VIGI_ENCODE_H=480
VIGI_ENCODE_FPS=6
VIGI_ENCODE_BR=350000
VIGI_X264_PRESET=ultrafast
VIGI_GEMINI_DEV=/dev/video6
EOF

cat >/etc/systemd/system/vigiclient.service.d/lowband.conf <<'EOF'
[Service]
Environment=VIGI_ENCODE_W=640
Environment=VIGI_ENCODE_H=480
Environment=VIGI_ENCODE_FPS=6
Environment=VIGI_ENCODE_BR=350000
Environment=VIGI_GEMINI_DEV=/dev/video6
Environment=VIGI_X264_PRESET=ultrafast
EOF

pkill -9 -f 'ffmpeg.*video6' 2>/dev/null || true
pkill -9 -f vigi-encode-gemini 2>/dev/null || true
pkill -9 -f vigi-encode-x264 2>/dev/null || true
pkill -9 -f vigi-boot-video 2>/dev/null || true

systemctl daemon-reload
: > /var/log/vigiclient.log
systemctl restart vigiclient
sleep 12
echo "=== STATUS ==="
systemctl is-active vigiclient
ps aux | grep -E 'ffmpeg|vigi-encode-gemini|clientrobot' | grep -v grep || true
ss -tnp | grep -E '94.23|:8043' || true
tail -15 /var/log/vigiclient.log
