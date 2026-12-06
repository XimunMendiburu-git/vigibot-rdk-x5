#!/usr/bin/env bash
# Restart mouth + cup only (keep face/bridge/websocket).
set -euo pipefail
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u

for pid in $(pgrep -f '/home/sunrise/[m]outh_open_alert.py' || true); do kill "$pid" 2>/dev/null || true; done
for pid in $(pgrep -f '/home/sunrise/[c]up_stereo_distance.py' || true); do kill "$pid" 2>/dev/null || true; done
fuser -k 8011/tcp 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
rm -f /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag
sleep 2

export MOUTH_OPEN_THRESH=0.28
export MOUTH_CLOSE_THRESH=0.16
export MOUTH_OPEN_CONFIRM_N=3
export CUP_REQUIRE_MOUTH=1
export CUP_START_GEMINI_AT_BOOT=0
export CUP_FREEZE_FACE=1
export CUP_MJPEG_MAX_FPS=8
export CUP_LEFT_MAX_HZ=6
export CUP_SEEK_TIMEOUT_S=120
export CUP_CLASS_NAMES="cup,bottle,wine glass,bowl"
export CUP_SCORE_TH=0.15
export MOUTH_HANDOFF_MAX_S=180
export MOUTH_FLUX_TRACE=/tmp/yolo_flux_trace.log
: >/tmp/yolo_flux_trace.log

nohup python3 /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo "mouth=$!"
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo "cup=$!"
if [[ -x /home/sunrise/inject_mouth_overlay.sh ]]; then
  bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi
# Ensure face BPU up after previous pause.
if [[ -x /home/sunrise/resume_face_bpu.sh ]]; then
  bash /home/sunrise/resume_face_bpu.sh 2>/dev/null || true
fi
sleep 4
echo '=== mouth ==='
curl -s --max-time 2 http://127.0.0.1:8011/status || true
echo
echo '=== cup ==='
cat /tmp/cup_seek_status.json 2>/dev/null || true
echo
echo '=== logs ==='
grep -E 'ready|freeze|open>=' /tmp/mouth_open_alert.log /tmp/cup_stereo_distance.log | tail -10
