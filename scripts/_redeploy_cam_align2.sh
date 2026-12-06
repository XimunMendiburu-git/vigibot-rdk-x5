#!/bin/bash
# Redeploy corrected R_tcp_cam (camZ→TCP X), restart UI+cup, probe Gemini.
set -e
cd /home/sunrise
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
export AIRBOT_CAM_MODE=tcp
export AIRBOT_CAM_PRESET=gemini_wrist_v1
export AIRBOT_CAM_SX=-1.0
export AIRBOT_CAM_SY=1.0
export AIRBOT_CAM_SZ=1.0
# Explicit matrix (camZ→TCPx, camX→TCPy, camY→−TCPz)
export AIRBOT_R_TCP_CAM="0,0,1,1,0,0,0,-1,0"

echo "=== 1) Stop cup + manual UI (keep face/usb0) ==="
if [ -f /tmp/cup_stereo_distance.pid ]; then kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true; fi
if [ -f /tmp/airbot_manual_ui.pid ]; then kill "$(cat /tmp/airbot_manual_ui.pid)" 2>/dev/null || true; fi
sleep 1
kill -9 "$(pgrep -n -f /home/sunrise/cup_stereo_distance.py)" 2>/dev/null || true
kill -9 "$(pgrep -n -f /home/sunrise/airbot_manual_ui.py)" 2>/dev/null || true
kill -9 "$(pgrep -n -f airbot_manual_ui.py)" 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
fuser -k 8014/tcp 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid /tmp/airbot_manual_ui.pid /tmp/airbot_manual_ui.active /tmp/airbot_estop.flag
sleep 1

echo "=== 2) Gemini recover ==="
set +u
source /opt/ros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
# Prefer keeping gemini_bridge for Face; restart orbbec node only.
pkill -f 'ros2 launch orbbec_camera' || true
pkill -f 'component_container' || true
sleep 2
rm -f /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid
nohup bash /home/sunrise/start_gemini_cup_pipeline.sh >/tmp/cup_stereo_pipeline.log 2>&1 &
sleep 14
echo "--- cam hz ---"
timeout 6 ros2 topic hz /camera/color/image_raw 2>&1 | head -8 || echo STILL_NO_HZ
echo "--- orbbec log ---"
tail -20 /tmp/cup_stereo_pipeline.log || true
ls -la /home/sunrise/.ros/log/latest 2>/dev/null | head -5 || true

echo "=== 3) Self-check R_tcp_cam ==="
python3 - <<'PY'
from airbot.cam_tcp import CamTcpExtrinsic
e = CamTcpExtrinsic.from_env()
print("DESC", e.describe())
for label, dcam in [
    ("+camZ 10mm", [0, 0, 0.01]),
    ("+camX 10mm", [0.01, 0, 0]),
    ("+camY 10mm", [0, 0.01, 0]),
]:
    d = e.cam_to_base(dcam, (0, 0, 0, 1))
    print(f"identity_quat {label} -> base mm", [round(x * 1000, 2) for x in d])
assert abs(e.cam_to_base([0, 0, 0.01], (0, 0, 0, 1))[2]) < 1e-9, "+camZ must NOT be pure +baseZ"
assert abs(e.cam_to_base([0, 0, 0.01], (0, 0, 0, 1))[0] - 0.01) < 1e-9, "+camZ -> +baseX at identity"
print("ASSERT_OK camZ→baseX (not baseZ)")
PY

echo "=== 4) Start cup + manual UI from /home/sunrise ==="
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_FORCE_LIVE=1
export AIRBOT_DRY_RUN=0
export CUP_REQUIRE_MOUTH=1
bash /home/sunrise/start_cup_seek.sh

# Force NODE path so we don't pick a stale vigibot-airbot copy
export AIRBOT_UI_CLIENT=rdk-x5-manual-ui
export AIRBOT_HOST=192.168.25.201
export AIRBOT_PORT=50071
export AIRBOT_UI_PORT=8014
nohup python3 -u /home/sunrise/airbot_manual_ui.py >/tmp/airbot_manual_ui.log 2>&1 &
echo $! >/tmp/airbot_manual_ui.pid
sleep 3

echo "=== 5) Verify UI cam buttons / extrinsic ==="
curl -s --max-time 3 http://127.0.0.1:8014/api/status | python3 - <<'PY'
import sys, json
d = json.load(sys.stdin)
s = d.get("status", d)
print("cam_mode=", s.get("cam_mode"))
print("cam_extrinsic=", s.get("cam_extrinsic"))
print("armed=", s.get("armed"), "connected=", s.get("connected"))
ori = s.get("orientation")
if ori:
    from airbot.cam_tcp import CamTcpExtrinsic
    e = CamTcpExtrinsic.from_env()
    d = e.cam_to_base([0, 0, 0.01], ori)
    print("LIVE_quat +camZ10mm -> base mm", [round(x * 1000, 2) for x in d])
    d2 = e.cam_to_base([0.01, 0, 0], ori)
    print("LIVE_quat +camX10mm -> base mm", [round(x * 1000, 2) for x in d2])
PY
curl -s --max-time 2 http://127.0.0.1:8014/overlay.js | grep -c 'data-cam' || echo "no data-cam in overlay"
ip -br addr show usb0
ss -ltn | grep -E '8000|8011|8012|8014' || true
echo DONE
