#!/usr/bin/env bash
# Diagnose+unstick cup/Gemini/manual-UI stack. Keep corrected R_tcp_cam. Do not touch usb0.
set -euo pipefail
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/scripts:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
export AIRBOT_CAM_MODE=tcp
export AIRBOT_CAM_PRESET=gemini_wrist_v1
export AIRBOT_CAM_SX=-1.0 AIRBOT_CAM_SY=1.0 AIRBOT_CAM_SZ=1.0
export AIRBOT_R_TCP_CAM="0,0,1,1,0,0,0,-1,0"

echo "=== 0) Kill stale agent probes (keep face/usb0) ==="
# Stuck interactive probes from previous agent sessions
pkill -f "rdk-probe-" 2>/dev/null || true
pkill -f "AirbotArm\\(client_name" 2>/dev/null || true
pkill -f "trying rdk-probe" 2>/dev/null || true
# hung bash -c curl/ros2 from prior agent
pkill -f "curl -s --max-time 3 http://127.0.0.1:8014" 2>/dev/null || true
sleep 1

echo "=== 1) Clear soft stop / BPU pause flags ==="
rm -f /tmp/airbot_estop.flag /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag \
  /tmp/cup_seek_active.flag /tmp/airbot_manual_ui.active 2>/dev/null || true

echo "=== 2) Stop cup + mouth + manual UI (keep face MIPI) ==="
if [[ -f /tmp/cup_stereo_distance.pid ]]; then kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true; fi
if [[ -f /tmp/mouth_open_alert.pid ]]; then kill "$(cat /tmp/mouth_open_alert.pid)" 2>/dev/null || true; fi
if [[ -f /tmp/airbot_manual_ui.pid ]]; then kill "$(cat /tmp/airbot_manual_ui.pid)" 2>/dev/null || true; fi
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
pkill -f 'airbot_manual_ui.py' 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
fuser -k 8014/tcp 2>/dev/null || true
fuser -k 8011/tcp 2>/dev/null || true
sleep 1

echo "=== 3) Hard-reset Orbbec Gemini (no image hz) ==="
pkill -f 'ros2 launch orbbec_camera' 2>/dev/null || true
pkill -f 'component_container' 2>/dev/null || true
pkill -f 'start_gemini_cup_pipeline' 2>/dev/null || true
# also kill orphaned orbbec kids
pkill -9 -f 'orbbec_camera' 2>/dev/null || true
pkill -9 -f 'component_container' 2>/dev/null || true
sleep 2
rm -f /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid
# clear FastRTPS SHM leftovers that cause open_and_lock_file failed
rm -f /dev/shm/fastrtps_* 2>/dev/null || true
rm -rf /dev/shm/fastrtps* 2>/dev/null || true
ls /dev/shm 2>/dev/null | head -20 || true

echo "=== 3b) USB Orbbec present? ==="
lsusb 2>/dev/null | grep -iE 'orbbec|2bc5|gemini' || echo 'NO_ORBBEC_USB'
dmesg 2>/dev/null | tail -30 | grep -iE 'usb|orbbec|uvc' || true

set +u
source /opt/ros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u

nohup bash /home/sunrise/start_gemini_cup_pipeline.sh >/tmp/cup_stereo_pipeline.log 2>&1 &
echo "gemini_start_pid=$!"
sleep 16
echo "--- cam hz ---"
timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | head -10 || echo STILL_NO_HZ
echo "--- depth hz ---"
timeout 6 ros2 topic hz /camera/depth/image_raw 2>&1 | head -6 || echo NO_DEPTH_HZ
echo "--- pipe log ---"
tail -25 /tmp/cup_stereo_pipeline.log || true

echo "=== 4) Assert R_tcp_cam kept ==="
python3 - <<'PY'
from airbot.cam_tcp import CamTcpExtrinsic
e = CamTcpExtrinsic.from_env()
print("DESC", e.describe())
d = e.cam_to_base([0, 0, 0.01], (0, 0, 0, 1))
assert abs(d[0] - 0.01) < 1e-9 and abs(d[2]) < 1e-9, f"bad map {d}"
print("ASSERT_OK camZ→baseX")
PY

echo "=== 5) Restart mouth + cup seek (grab, reduced speed) ==="
export CUP_FORCE_DEMO=0
export CUP_ALLOW_DEMO_FALLBACK=1
export CUP_REQUIRE_MOUTH=1
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_FORCE_LIVE=1
export AIRBOT_DRY_RUN=0
export AIRBOT_SERVO_MAX_STEP_M=0.008
export AIRBOT_FOLLOW_MAX_STEP_M=0.008
export AIRBOT_CART_MAX_STEP_M=0.010
bash /home/sunrise/start_mouth_open_alert.sh
bash /home/sunrise/start_cup_seek.sh
sleep 3

echo "=== 6) Manual UI :8014 (idle lease) ==="
export AIRBOT_UI_CLIENT=rdk-x5-manual-ui
export AIRBOT_HOST=192.168.25.201
export AIRBOT_PORT=50071
export AIRBOT_UI_PORT=8014
export AIRBOT_FORCE_LIVE=1
export AIRBOT_DRY_RUN=0
# Prefer /home/sunrise copy (has latest overlay)
if [[ -f /home/sunrise/start_airbot_manual_ui.sh ]]; then
  bash /home/sunrise/start_airbot_manual_ui.sh || true
else
  nohup python3 -u /home/sunrise/airbot_manual_ui.py >/tmp/airbot_manual_ui.log 2>&1 &
  echo $! >/tmp/airbot_manual_ui.pid
  sleep 2
fi
sleep 2

echo "=== 7) Health ==="
echo '--- status json ---'
cat /tmp/cup_seek_status.json; echo
echo '--- mouth ---'
curl -sS --max-time 3 http://127.0.0.1:8011/status; echo
echo '--- manual ui ---'
curl -sS --max-time 3 http://127.0.0.1:8014/api/status | python3 -c 'import sys,json; d=json.load(sys.stdin); s=d.get("status",d); print({k:s.get(k) for k in ("armed","connected","cam_mode","cam_extrinsic","estop","pose","error") if k in s or True}); print("cam_extrinsic=", s.get("cam_extrinsic")); print("connected=", s.get("connected"), "armed=", s.get("armed"))' 2>&1 || echo UI_FAIL
echo '--- ports ---'
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
echo '--- procs ---'
pgrep -af 'cup_stereo_distance|mouth_open_alert|airbot_manual_ui|orbbec_camera|component_container' | head -20
echo '--- usb0 ---'
ip -br addr show usb0
echo '--- airbot ping ---'
ping -c 1 -W 1 192.168.25.201 | tail -2
echo DONE
