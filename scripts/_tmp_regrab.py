from pathlib import Path
Path("/tmp/regrab.sh").write_text("""#!/bin/bash
set -e
# stop cup only (pidfile), keep face/mouth/usb0
if [ -f /tmp/cup_stereo_distance.pid ]; then kill $(cat /tmp/cup_stereo_distance.pid) 2>/dev/null || true; fi
sleep 2
kill -9 $(pgrep -n -f /home/sunrise/cup_stereo_distance.py) 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/mouth_open_alert.flag /tmp/airbot_estop.flag /tmp/airbot_manual_ui.pid /tmp/airbot_manual_ui.active
# ensure manual ui down for lease
kill $(pgrep -n -f airbot_manual_ui.py) 2>/dev/null || true
sleep 1
export CUP_REQUIRE_MOUTH=1
export CUP_START_GEMINI_AT_BOOT=1
export CUP_AUTO_START_STEREO=1
export CUP_FREEZE_FACE=0
export CUP_CLASS_NAMES=cup,bottle
export AIRBOT_ENABLE=1
export AIRBOT_AUTO_APPROACH=1
export AIRBOT_FOLLOW_2D=1
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_DRY_RUN=0
export AIRBOT_FORCE_LIVE=1
export AIRBOT_HOST=192.168.25.201
export AIRBOT_PORT=50071
export AIRBOT_CLIENT_NAME=rdk-x5-cup-grab-$$
export AIRBOT_SERVO_MAX_STEP_M=0.008
export AIRBOT_CART_MAX_STEP_M=0.010
export AIRBOT_Z_MIN_M=0.10
export PYTHONPATH=/home/sunrise:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}
bash /home/sunrise/start_cup_seek.sh
sleep 4
echo '{"src":"clean_grab","ts":1}' >/tmp/mouth_open_alert.flag
sleep 15
echo STATUS:
cat /tmp/cup_seek_status.json
echo
echo LOG:
tail -50 /tmp/cup_stereo_distance.log
echo
echo USB0:
ip -br addr show usb0
echo PORTS:
ss -ltn | grep -E '8000|8011|8012|8014' || true
""")
print("wrote")