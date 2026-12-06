#!/usr/bin/env bash
set -euo pipefail
# Redeploy cup node with longer hold + phase fix, force seek.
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
export CUP_SCORE_TH=0.12
export CUP_CONFIRM_N=1
export CUP_SEEK_TIMEOUT_S=240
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
export AIRBOT_FOLLOW_GAIN=0.65
export AIRBOT_FOLLOW_DEADZONE=0.05
export AIRBOT_FOLLOW_MAX_STEP_M=0.012
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo $! >/tmp/cup_stereo_distance.pid
echo "cup_pid=$(cat /tmp/cup_stereo_distance.pid)"
sleep 3
rm -f /tmp/mouth_open_alert.flag
sleep 0.2
echo "{\"src\":\"retrigger\",\"ts\":$(date +%s)}" >/tmp/mouth_open_alert.flag
sleep 12
echo "=== STATUS ==="
cat /tmp/cup_seek_status.json || true
echo
grep -E 'AIRBOT ready|FOLLOW|enter approach|bottle|cup|bowl|wine|dry_run' /tmp/cup_stereo_distance.log | tail -25
echo DONE
