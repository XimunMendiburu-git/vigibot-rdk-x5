#!/bin/bash
# Deploy lateral SX polarity fix (AIRBOT_CAM_SX=-1) + anti-windup.
# Restart cup seeker; preserve / reassert :8014. Do NOT rewrite R_tcp_cam.
set -e
cd /home/sunrise

sed -i 's/\r$//' \
  /home/sunrise/start_cup_seek.sh \
  /home/sunrise/start_airbot_manual_ui.sh \
  /home/sunrise/airbot/visual_servo.py \
  /home/sunrise/airbot/cam_tcp.py \
  /home/sunrise/vigibot-airbot/scripts/airbot/visual_servo.py \
  /home/sunrise/vigibot-airbot/scripts/airbot/cam_tcp.py \
  /home/sunrise/vigibot-airbot/scripts/start_cup_seek.sh \
  /home/sunrise/vigibot-airbot/scripts/start_airbot_manual_ui.sh \
  2>/dev/null || true

# Mirror into vigibot-airbot tree if present.
for f in visual_servo.py cam_tcp.py; do
  if [ -f "/home/sunrise/airbot/$f" ] && [ -d /home/sunrise/vigibot-airbot/scripts/airbot ]; then
    cp -f "/home/sunrise/airbot/$f" "/home/sunrise/vigibot-airbot/scripts/airbot/$f"
  fi
done
for f in start_cup_seek.sh start_airbot_manual_ui.sh; do
  if [ -f "/home/sunrise/$f" ] && [ -d /home/sunrise/vigibot-airbot/scripts ]; then
    cp -f "/home/sunrise/$f" "/home/sunrise/vigibot-airbot/scripts/$f"
  fi
done

chmod +x /home/sunrise/start_cup_seek.sh /home/sunrise/start_airbot_manual_ui.sh 2>/dev/null || true

python3 - <<'PY'
import os

os.environ["AIRBOT_CAM_MODE"] = "tcp"
os.environ["AIRBOT_CAM_PRESET"] = "gemini_wrist_v1"
os.environ["AIRBOT_R_TCP_CAM"] = "0,0,1,1,0,0,0,-1,0"
# Unset so CamTcpExtrinsic default applies.
os.environ.pop("AIRBOT_CAM_SX", None)
os.environ.pop("AIRBOT_CAM_SY", None)
os.environ.pop("AIRBOT_CAM_SZ", None)

from airbot.cam_tcp import CamTcpExtrinsic
from airbot.visual_servo import EyeInHandServo

e = CamTcpExtrinsic.from_env()
print(e.describe())
assert e.r_tcp_cam[0] == [0.0, 0.0, 1.0]
assert e.r_tcp_cam[1] == [1.0, 0.0, 0.0]
assert e.r_tcp_cam[2] == [0.0, -1.0, 0.0]
assert abs(e.sx + 1.0) < 1e-9, f"expected SX=-1, got {e.sx}"
print("SX_FLIP_OK default", e.sx)

src = open("/home/sunrise/airbot/visual_servo.py", encoding="utf-8").read()
assert "_maybe_anti_windup_u" in src
assert "_servo_u_sign" in src
assert "ANTI_WINDUP_U" in src
print("ANTI_WINDUP_OK")

# Identity quat: +1mm commanded camX → base after SX=-1 & R
d = e.cam_to_base([0.001, 0.0, 0.0], (0.0, 0.0, 0.0, 1.0))
print("identity_quat +camX1mm -> base_mm", [round(x * 1000, 2) for x in d])
# With SX=-1 and R row1=[1,0,0]: camX → -TCP_Y → base Y = -1mm
assert abs(d[1] + 0.001) < 1e-9, d
print("LATERAL_MAP_OK")
PY

# Restart cup only (then ensure UI still on :8014).
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
pkill -f 'cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/airbot_estop.flag

bash /home/sunrise/start_cup_seek.sh
sleep 3

# Preserve :8014 — restart only if down.
if ! ss -ltn | grep -q ':8014'; then
  echo "=== :8014 down → restart manual UI ==="
  bash /home/sunrise/start_airbot_manual_ui.sh || true
else
  echo "=== :8014 still up — restart UI to pick SX=-1 ==="
  bash /home/sunrise/start_airbot_manual_ui.sh || true
fi
sleep 2

echo "=== processes ==="
pgrep -af 'cup_stereo_distance|airbot_manual_ui' | grep -v bash || true
echo "=== env from start scripts ==="
grep -E 'AIRBOT_CAM_SX' /home/sunrise/start_cup_seek.sh | head -3
echo "=== ports ==="
ss -ltn | grep -E '8012|8014|8000' || true
echo "=== cup log (SX/ANTI/uv) ==="
grep -E 'SX=|ANTI_WINDUP|err_uv|CENTRE_SEUL|APPROCHE|cam=' /tmp/cup_stereo_distance.log 2>/dev/null | tail -20 || true
echo DONE
