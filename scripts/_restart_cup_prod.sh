#!/bin/bash
set -e
sed -i 's/\r$//' /home/sunrise/cup_stereo_distance.py
rm -f /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag
for pid in $(pgrep -f '/home/sunrise/[c]up_stereo_distance.py' || true); do
  kill "$pid" 2>/dev/null || true
done
fuser -k 8012/tcp 2>/dev/null || true
sleep 2
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
unset CUP_CLASS_NAMES || true
export CUP_CLASS_NAMES="cup,bottle,wine glass,bowl"
export CUP_SCORE_TH=0.18
export CUP_CONFIRM_N=1
export CUP_SEEK_TIMEOUT_S=120
# Grace without cup before returning to mouth (not a fixed cut while tracking).
export CUP_FOUND_HOLD_S=20
# 0 = keep YOLO+depth as long as the cup is seen.
export CUP_FOUND_MAX_S=0
export CUP_MJPEG_MAX_FPS=12
export CUP_LEFT_MAX_HZ=10
# Ask runtime for both Bayes cores when present (this BSP often reports core_num=1).
export CUP_BPU_CORES="0,1"
export CUP_BPU_PRIORITY=0
# AIRBOT P7 (eye-in-hand). Keep DRY_RUN until 192.168.25.201 is reachable + grpcio installed.
export AIRBOT_ENABLE=1
export AIRBOT_AUTO_APPROACH=1
export AIRBOT_DRY_RUN="${AIRBOT_DRY_RUN:-1}"
export AIRBOT_HOST="${AIRBOT_HOST:-192.168.25.201}"
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo "cup=$!"
sleep 2
if [ -x /home/sunrise/resume_face_bpu.sh ]; then
  bash /home/sunrise/resume_face_bpu.sh || true
fi
curl -s http://127.0.0.1:8012/api/control; echo
python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")))'
