#!/bin/bash
# Deploy cam↔TCP align + restart manual UI + cup grab (keep usb0 / Face :8000).
set -e
cd /home/sunrise

# Sync airbot package
mkdir -p /home/sunrise/airbot
for f in cam_tcp.py visual_servo.py grasp_sequence.py; do
  if [ -f "/home/sunrise/$f" ]; then :; fi
done

# Soft-stop arm competitors without ESTOP
if [ -f /tmp/cup_stereo_distance.pid ]; then kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true; fi
if [ -f /tmp/airbot_manual_ui.pid ]; then kill "$(cat /tmp/airbot_manual_ui.pid)" 2>/dev/null || true; fi
sleep 1
kill -9 "$(pgrep -n -f /home/sunrise/cup_stereo_distance.py)" 2>/dev/null || true
kill -9 "$(pgrep -n -f airbot_manual_ui.py)" 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
fuser -k 8014/tcp 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid /tmp/airbot_manual_ui.pid /tmp/airbot_manual_ui.active /tmp/airbot_estop.flag /tmp/mouth_open_alert.flag

# Recover Gemini if color is silent
set +u
source /opt/ros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
if ! timeout 3 ros2 topic hz /camera/color/image_raw >/tmp/cam_hz.txt 2>&1; then
  echo "Gemini silent — restart pipeline"
  pkill -f orbbec_camera || true
  sleep 2
  rm -f /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid
  nohup bash /home/sunrise/start_gemini_cup_pipeline.sh >/tmp/cup_stereo_pipeline.log 2>&1 &
  sleep 10
fi
timeout 4 ros2 topic hz /camera/color/image_raw || echo STILL_NO_HZ

export AIRBOT_CAM_MODE=tcp
export AIRBOT_CAM_PRESET=gemini_wrist_v1
export AIRBOT_CAM_SX=-1.0
export AIRBOT_CAM_SY=1.0
export AIRBOT_CAM_SZ=1.0
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_FORCE_LIVE=1
export AIRBOT_DRY_RUN=0
export CUP_REQUIRE_MOUTH=1

bash /home/sunrise/start_cup_seek.sh
# Manual UI for calib (±camX/Y/Z)
if [ -x /home/sunrise/start_airbot_manual_ui.sh ]; then
  bash /home/sunrise/start_airbot_manual_ui.sh || true
elif [ -x /home/sunrise/vigibot-airbot/scripts/start_airbot_manual_ui.sh ]; then
  bash /home/sunrise/vigibot-airbot/scripts/start_airbot_manual_ui.sh || true
fi

sleep 2
echo "=== extrinsic self-check ==="
python3 - <<'PY'
from airbot.cam_tcp import CamTcpExtrinsic
e = CamTcpExtrinsic.from_env()
print(e.describe())
# At identity quat, +camZ should equal +TCP Z = (0,0,1) for I mount
d = e.cam_to_base([0,0,0.01], (0,0,0,1))
print("identity_quat +camZ10mm -> base", [round(x*1000,2) for x in d], "mm")
d2 = e.cam_to_base([0.01,0,0], (0,0,0,1))
print("identity_quat +camX10mm -> base", [round(x*1000,2) for x in d2], "mm")
PY
echo "=== status ==="
cat /tmp/cup_seek_status.json 2>/dev/null || true
echo
curl -s --max-time 2 http://127.0.0.1:8014/api/status | python3 -c 'import sys,json; d=json.load(sys.stdin); s=d.get("status",d); print("cam_mode",s.get("cam_mode"), s.get("cam_extrinsic","")[:120])' 2>/dev/null || echo "manual_ui not up yet"
ip -br addr show usb0
ss -ltn | grep -E '8000|8011|8012|8014' || true
echo DONE
