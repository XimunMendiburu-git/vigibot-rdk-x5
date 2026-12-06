#!/usr/bin/env bash
# Mouth-open alert → YOLO cup → reduced-speed AIRBOT approach + GRASP.
# Keeps Face UI (:8000) + mouth overlay (:8011) + usb0. Stops competing arm controllers.
set -euo pipefail
export HOME=/home/sunrise
cd /home/sunrise

echo "=== 1) Stop competing arm controllers (no ESTOP) ==="
# Manual UI holds AIRBOT lease (preempt denied) — stop it for grab; restored on idle.
if [[ -f /tmp/airbot_manual_ui.pid ]]; then
  kill "$(cat /tmp/airbot_manual_ui.pid)" 2>/dev/null || true
fi
pkill -9 -f 'airbot_manual_ui.py' 2>/dev/null || true
pkill -9 -f 'mouth_approach_ptp.py' 2>/dev/null || true
pkill -9 -f 'ee_teleop_bridge.py' 2>/dev/null || true
fuser -k 8013/tcp 2>/dev/null || true
fuser -k 8014/tcp 2>/dev/null || true
rm -f /tmp/mouth_approach_ptp.pid /tmp/airbot_manual_ui.active /tmp/airbot_manual_ui.pid /tmp/airbot_estop.flag
sleep 1

echo "=== 2) Restart cup seek in GRAB mode ==="
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
pkill -f 'cup_stereo_distance.py' 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/mouth_open_alert.flag
sleep 2

# Ensure mouth alert HTTP stays up
if ! pgrep -f '/home/sunrise/mouth_open_alert.py' >/dev/null; then
  bash /home/sunrise/start_mouth_open_alert.sh || true
  sleep 1
  bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi

export CUP_REQUIRE_MOUTH=1
export CUP_START_GEMINI_AT_BOOT=1
export CUP_AUTO_START_STEREO=1
export CUP_FREEZE_FACE=0
export CUP_CLASS_NAMES="cup,bottle"
export CUP_SCORE_TH=0.18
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
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_DRY_RUN=0
export AIRBOT_FORCE_LIVE=1
export AIRBOT_HOST=192.168.25.201
export AIRBOT_PORT=50071
export AIRBOT_CLIENT_NAME="rdk-x5-cup-grab-$$"
export AIRBOT_GRASP_Z_M=0.20
export AIRBOT_SERVO_MAX_STEP_M=0.008
export AIRBOT_FOLLOW_MAX_STEP_M=0.008
export AIRBOT_CART_MAX_STEP_M=0.010
export AIRBOT_Z_MIN_M=0.10
export AIRBOT_FOLLOW_GAIN=0.45
export AIRBOT_SERVO_GAIN_XY=0.40
export AIRBOT_SERVO_GAIN_Z=0.30
export AIRBOT_GRASP_PUSH_M=0.05
export AIRBOT_GRASP_LIFT_M=0.06
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"

bash /home/sunrise/start_cup_seek.sh
sleep 3

echo "=== 3) Status ==="
pgrep -af 'cup_stereo_distance|mouth_open_alert|mouth_approach' | grep -v bash || true
echo "--- cup status ---"
cat /tmp/cup_seek_status.json 2>/dev/null || echo NO_STATUS
echo
echo "--- usb0 ---"
ip -br addr show usb0 || true
echo "--- ports ---"
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
echo "DONE mouth→grab armed (wait for mouth open ≥ hold_s)"
