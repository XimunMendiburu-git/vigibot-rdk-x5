#!/usr/bin/env bash
# Patch sys.json (+ROTATE), rebuild pose+x264 encoders, restart vigiclient.
set -euo pipefail
DST=/usr/local/vigiclient
INC=/home/sunrise/x5-hobot-spdev/src/include
if [[ ! -d "$INC" ]]; then
  INC=/usr/include
fi

for f in vigi_rotate.h vigi_camera.h vigi_tap.h \
         vigi-encode-x264.cpp vigi-encode-pose.cpp vigi-encode-yolo.cpp \
         pose_post_process.cpp pose_post_process.hpp \
         yolov5_post_process.cpp yolov5_post_process.hpp \
         vigi-encode-pose.sh vigi-encode-rdk.sh vigi-encode-yolo.sh \
         vigi-encode-stereo.sh vigi-encode-stereo.cpp; do
  if [[ -f "/tmp/$f" ]]; then
    tr -d '\r' < "/tmp/$f" > "$DST/$f"
  fi
done
chmod +x "$DST"/vigi-encode-*.sh 2>/dev/null || true

python3 - <<'PY'
import json
from pathlib import Path
path = Path("/usr/local/vigiclient/sys.json")
data = json.loads(path.read_text())
def with_rotate(script):
    return [script, "WIDTH ", "HEIGHT ", "FPS ", "BITRATE ", "ROTATE"]
wanted = [
    with_rotate("/usr/local/vigiclient/vigi-encode-rdk.sh "),
    with_rotate("/usr/local/vigiclient/vigi-encode-yolo.sh "),
    with_rotate("/usr/local/vigiclient/vigi-encode-pose.sh "),
    with_rotate("/usr/local/vigiclient/vigi-encode-stereo.sh "),
]
cmds = data.setdefault("CMDDIFFUSION", [])
changed = False
while len(cmds) < len(wanted):
    cmds.append(wanted[len(cmds)])
    changed = True
for i, w in enumerate(wanted):
    if cmds[i] != w:
        cmds[i] = w
        changed = True
if changed:
    path.write_text(json.dumps(data, indent=1) + "\n")
    print("sys.json CMDDIFFUSION updated with ROTATE")
else:
    print("sys.json already has ROTATE")
print(json.dumps(cmds, indent=2))
PY

systemctl stop vigiclient 2>/dev/null || true
# Kill leftover encoders so CSI is free after restart.
while read -r pid cmd; do
  case "$cmd" in
    *apply-video-rotate*) ;;
    *vigi-encode*)
      kill -9 "$pid" 2>/dev/null || true
      ;;
  esac
done < <(ps -eo pid=,args=)
sleep 1

echo "==> build x264 (180° pure NV12; no OpenCV link)"
g++ -O2 -std=c++17 "$DST/vigi-encode-x264.cpp" \
  -o "$DST/vigi-encode-x264" \
  -I"$INC" -I"$DST" -lx264 -lspcdev -lpthread
chmod +x "$DST/vigi-encode-x264"

echo "==> build pose"
g++ -O2 -std=c++17 \
  "$DST/vigi-encode-pose.cpp" "$DST/pose_post_process.cpp" \
  -o "$DST/vigi-encode-pose" \
  -I"$INC" -I"$DST" -lx264 -lspcdev -ldnn -lopencv_world -lpthread
chmod +x "$DST/vigi-encode-pose"

if [[ -f "$DST/vigi-encode-yolo.cpp" && -f "$DST/yolov5_post_process.cpp" ]]; then
  echo "==> build yolo"
  g++ -O2 -std=c++17 \
    "$DST/vigi-encode-yolo.cpp" "$DST/yolov5_post_process.cpp" \
    -o "$DST/vigi-encode-yolo" \
    -I"$INC" -I"$DST" -lx264 -lspcdev -ldnn -lopencv_world -lpthread \
    && chmod +x "$DST/vigi-encode-yolo" || echo "yolo build skipped/failed"
fi

systemctl start vigiclient
sleep 8
echo "==> encoders"
pgrep -af '/usr/local/vigiclient/vigi-encode' | grep -v pgrep || true
echo "==> log rotate"
journalctl -u vigiclient --since "30 sec ago" --no-pager 2>/dev/null \
  | grep -iE 'rot=|ROTATE|Diffusion|Starting' | tail -20 || true
grep -iE 'rot=' /var/log/vigiclient.log 2>/dev/null | tail -10 || true
