#!/usr/bin/env bash
# Restart cup node with unique AIRBOT client (live follow, no teleop lease clash).
set -euo pipefail
pkill -f ee_teleop_bridge.py 2>/dev/null || true
sleep 1
pkill -f '/home/sunrise/[c]up_stereo_distance.py' 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
rm -f /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/airbot_estop.flag
sleep 2

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u

export CUP_REQUIRE_MOUTH=1
export CUP_START_GEMINI_AT_BOOT=0
export CUP_AUTO_START_STEREO=1
export CUP_FREEZE_FACE=1
export CUP_CLASS_NAMES="cup,bottle,wine glass,bowl"
export CUP_SCORE_TH=0.15
export CUP_CONFIRM_N=1
export CUP_SEEK_TIMEOUT_S=180
export CUP_FOUND_HOLD_S=90
export CUP_FOUND_MAX_S=0
export CUP_MJPEG_MAX_FPS=10
export CUP_LEFT_MAX_HZ=8
export CUP_STEREO_SCRIPT=/home/sunrise/start_gemini_cup_pipeline.sh
export AIRBOT_ENABLE=1
export AIRBOT_AUTO_APPROACH=1
export AIRBOT_FOLLOW_2D=1
export AIRBOT_FOLLOW_ONLY=1
export AIRBOT_DRY_RUN=0
export AIRBOT_FORCE_LIVE=1
export AIRBOT_HOST=192.168.25.201
export AIRBOT_PORT=50071
export AIRBOT_CLIENT_NAME=rdk-x5-cup-follow
export AIRBOT_FOLLOW_GAIN=0.55
export AIRBOT_FOLLOW_DEADZONE=0.06
export AIRBOT_FOLLOW_MAX_STEP_M=0.010
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"

nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo $! >/tmp/cup_stereo_distance.pid
echo "cup_pid=$(cat /tmp/cup_stereo_distance.pid)"
sleep 3
rm -f /tmp/mouth_open_alert.flag
sleep 0.2
echo "{\"src\":\"live_follow\",\"ts\":$(date +%s)}" >/tmp/mouth_open_alert.flag
sleep 10
echo "=== STATUS ==="
cat /tmp/cup_seek_status.json 2>/dev/null || true
echo
echo "=== LOG ==="
grep -E 'AIRBOT|dry_run|FOLLOW|approach|YOLO seek|enter approach|connect failed|ready dry' /tmp/cup_stereo_distance.log | tail -30
echo "=== USB ==="
ip -4 addr show usb0 | grep inet || true
pgrep -af 'cup_stereo|orbbec|gemini_bridge|mouth_open' | grep -v bash | head -15
echo DONE
