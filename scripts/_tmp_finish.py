from pathlib import Path
Path("/tmp/finish_mui.sh").write_text("""#!/bin/bash
set +e
export AIRBOT_CAM_MODE=tcp
export AIRBOT_CAM_PRESET=gemini_wrist_v1
export AIRBOT_CAM_SX=-1.0
export AIRBOT_CAM_SY=1.0
export AIRBOT_CAM_SZ=1.0
export AIRBOT_FORCE_LIVE=1
export AIRBOT_DRY_RUN=0
export AIRBOT_UI_PORT=8014
export PYTHONPATH=/home/sunrise:/home/sunrise/vigibot-airbot/scripts:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}

cp -f /home/sunrise/airbot_manual_ui.py /home/sunrise/vigibot-airbot/scripts/airbot_manual_ui.py 2>/dev/null
cp -f /home/sunrise/airbot/cam_tcp.py /home/sunrise/vigibot-airbot/scripts/airbot/ 2>/dev/null
cp -f /home/sunrise/airbot/visual_servo.py /home/sunrise/vigibot-airbot/scripts/airbot/ 2>/dev/null

if [ -f /tmp/airbot_manual_ui.pid ]; then
  kill $(cat /tmp/airbot_manual_ui.pid) 2>/dev/null
fi
sleep 1
fuser -k 8014/tcp 2>/dev/null
sleep 1
nohup python3 -u /home/sunrise/airbot_manual_ui.py >/tmp/airbot_manual_ui.log 2>&1 &
echo $! >/tmp/airbot_manual_ui.pid
echo mui_pid=$(cat /tmp/airbot_manual_ui.pid)
sleep 4
echo === STATUS ===
curl -sS --max-time 3 http://127.0.0.1:8014/api/status
echo
echo === OVERLAY CAM BUTTONS ===
curl -sS --max-time 2 http://127.0.0.1:8014/overlay.js | grep -E 'data-cam|jog_cam|cam_mode|camX' | head -20
echo === EXTRINSIC ===
python3 - <<'PY'
from airbot.cam_tcp import CamTcpExtrinsic
e = CamTcpExtrinsic.from_env()
print(e.describe())
print('+camZ', [round(x*1000,1) for x in e.cam_to_base([0,0,0.01], (0,0,0,1))], 'mm')
print('+camX', [round(x*1000,1) for x in e.cam_to_base([0.01,0,0], (0,0,0,1))], 'mm')
print('+camY', [round(x*1000,1) for x in e.cam_to_base([0,0.01,0], (0,0,0,1))], 'mm')
PY
echo === GEMINI ===
source /opt/ros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null
timeout 5 ros2 topic hz /camera/color/image_raw 2>&1 | head -6 || echo STILL_NO_HZ
echo === CUP ===
cat /tmp/cup_seek_status.json 2>/dev/null
echo
pgrep -af cup_stereo_distance.py | head -3
pgrep -af airbot_manual_ui.py | head -3
ip -br addr show usb0
ss -ltn | grep -E '8000|8011|8012|8014'
echo DONE
""")
print("ok")