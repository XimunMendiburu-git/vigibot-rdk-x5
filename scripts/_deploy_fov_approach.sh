#!/bin/bash
# Deploy FOV-gated approach law + restart cup seeker (preserve :8014).
set -e
cd /home/sunrise

sed -i 's/\r$//' \
  /home/sunrise/cup_stereo_distance.py \
  /home/sunrise/start_cup_seek.sh \
  /home/sunrise/airbot/visual_servo.py \
  /home/sunrise/airbot/grasp_sequence.py
chmod +x /home/sunrise/start_cup_seek.sh /home/sunrise/cup_stereo_distance.py

if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/airbot_estop.flag

python3 - <<'PY'
from airbot.visual_servo import EyeInHandServo
import inspect
import os

sig = inspect.signature(EyeInHandServo.step)
print("step_params", list(sig.parameters))
assert "u" in sig.parameters and "v" in sig.parameters
src = open("/home/sunrise/airbot/visual_servo.py", encoding="utf-8").read()
assert "approach_gate_frac" in src
assert "CENTRE_SEUL" in src
cup = open("/home/sunrise/cup_stereo_distance.py", encoding="utf-8").read()
assert "_on_cup_lost_servo" in cup
assert "_yolo_grasp_watch_frame" in cup
sh = open("/home/sunrise/start_cup_seek.sh", encoding="utf-8").read()
assert "AIRBOT_APPROACH_GATE_FRAC" in sh
print("FOV_LAW_OK")

os.environ.setdefault("AIRBOT_CAM_MODE", "tcp")
os.environ.setdefault("AIRBOT_CAM_PRESET", "gemini_wrist_v1")
os.environ.setdefault("AIRBOT_R_TCP_CAM", "0,0,1,1,0,0,0,-1,0")
from airbot.cam_tcp import CamTcpExtrinsic

e = CamTcpExtrinsic.from_env()
print(e.describe())
r = getattr(e, "r_tcp_cam", None) or getattr(e, "R_tcp_cam", None)
print("R_tcp_cam", r)
assert r[0] == [0.0, 0.0, 1.0]
assert r[1] == [1.0, 0.0, 0.0]
assert r[2] == [0.0, -1.0, 0.0]
print("R_TCP_CAM_OK")
PY

bash /home/sunrise/start_cup_seek.sh
sleep 3

if [ -x /home/sunrise/start_airbot_manual_ui.sh ]; then
  bash /home/sunrise/start_airbot_manual_ui.sh || true
elif [ -x /home/sunrise/vigibot-airbot/scripts/start_airbot_manual_ui.sh ]; then
  bash /home/sunrise/vigibot-airbot/scripts/start_airbot_manual_ui.sh || true
fi
sleep 2

echo "=== processes ==="
pgrep -af 'cup_stereo_distance|mouth_open_alert|airbot_manual_ui' | grep -v bash || true
echo "=== cup log ==="
grep -E 'ready|GRAB|AIRBOT|APPROACH|cam=|grasp_z|GATE|follow_only|FOV' /tmp/cup_stereo_distance.log 2>/dev/null | tail -30 || true
echo "=== ports ==="
ss -ltn | grep -E '8012|8014|8000' || true
echo "=== status ==="
python3 - <<'PY'
import json
try:
    d = json.load(open("/tmp/cup_seek_status.json", encoding="utf-8"))
    print(json.dumps({k: d.get(k) for k in ("phase", "message", "cup_found")}, ensure_ascii=False))
except Exception as exc:
    print("no status:", exc)
PY
echo DONE
