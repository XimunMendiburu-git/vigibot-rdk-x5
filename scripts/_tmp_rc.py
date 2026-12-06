from pathlib import Path
Path("/tmp/restart_cup_cam.sh").write_text("""#!/bin/bash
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
if [ -f /tmp/cup_stereo_distance.pid ]; then kill $(cat /tmp/cup_stereo_distance.pid) 2>/dev/null || true; fi
sleep 1
bash /home/sunrise/start_cup_seek.sh
sleep 2
python3 - <<'PY'
from airbot.cam_tcp import CamTcpExtrinsic
e = CamTcpExtrinsic.from_env()
print(e.describe())
print('camZ@I', [round(x*1000,1) for x in e.cam_to_base([0,0,0.01], (0,0,0,1))], 'mm')
PY
curl -s --max-time 2 http://127.0.0.1:8014/api/status | python3 -c 'import sys,json; s=json.load(sys.stdin)["status"]; print("ui", s.get("cam_mode"), s.get("cam_extrinsic"))'
cat /tmp/cup_seek_status.json
echo
ip -br addr show usb0
""")
print("ok")