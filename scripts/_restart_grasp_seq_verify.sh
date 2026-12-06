#!/usr/bin/env bash
# Restart mouth+cup after grasp sequence deploy; dry-log sequence path.
set -eo pipefail
cd /home/sunrise

if [ -f /tmp/cup_stereo_distance.pid ]; then kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true; fi
if [ -f /tmp/mouth_open_alert.pid ]; then kill "$(cat /tmp/mouth_open_alert.pid)" 2>/dev/null || true; fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid /tmp/mouth_open_alert.pid /tmp/mouth_open_alert.flag \
  /tmp/cup_seek_active.flag /tmp/airbot_estop.flag
sleep 0.5

python3 - <<'PY'
import os, sys
os.environ["AIRBOT_CAM_MODE"] = "tcp"
os.environ["AIRBOT_CAM_PRESET"] = "gemini_wrist_v1"
os.environ["AIRBOT_R_TCP_CAM"] = "0,0,1,1,0,0,0,-1,0"
os.environ["AIRBOT_GRASP_Z_M"] = "0.25"
os.environ["AIRBOT_GRASP_PUSH_M"] = "0.19"
os.environ["AIRBOT_GRASP_LIFT_M"] = "0.05"
os.environ["AIRBOT_GRASP_RETREAT_M"] = "0.19"
os.environ["AIRBOT_DRY_RUN"] = "1"
sys.path.insert(0, "/home/sunrise")
from airbot.cam_tcp import CamTcpExtrinsic
from airbot.driver import AirbotArm
from airbot.grasp_sequence import GraspSequence
from airbot.visual_servo import EyeInHandServo

e = CamTcpExtrinsic.from_env()
print("EXTRINSIC", e.describe())
d = e.cam_to_base([0, 0, 0.19], (0, 0, 0, 1))
print("ADVANCE_19 identity_quat cam+Z0.19 -> base mm", [round(x * 1000, 1) for x in d])
d2 = e.cam_to_base([0, 0, -0.19], (0, 0, 0, 1))
print("RETREAT_19 identity_quat cam-Z0.19 -> base mm", [round(x * 1000, 1) for x in d2])
arm = AirbotArm(dry_run=True, client_name="rdk-grasp-dry-check")
arm.connect()
arm.arm()
steps = []
gs = GraspSequence(arm)
r = gs.run(log=print, on_step=lambda s: steps.append(s))
print("STEPS", steps)
print("RESULT", r.ok, r.message)
servo = EyeInHandServo(arm)
print(
    "SERVO z_target",
    servo.z_target,
    "center_frac",
    servo.center_frac_tol,
    "center_px",
    servo.center_px_tol,
)
st = servo.step_image(320, 240, 640, 480, report_ready=True)
print("CENTER mid1", st.ready, st.message)
servo.step_image(320, 240, 640, 480, report_ready=True)
st = servo.step_image(320, 240, 640, 480, report_ready=True)
print("CENTER mid3", st.ready, st.message)
print("DRY_OK")
PY

bash /home/sunrise/start_mouth_open_alert.sh
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_FORCE_LIVE=1
export AIRBOT_DRY_RUN=0
export CUP_REQUIRE_MOUTH=1
bash /home/sunrise/start_cup_seek.sh
sleep 2

echo "==== procs ===="
pgrep -af 'cup_stereo_distance|mouth_open_alert' || true
echo "==== cup log ===="
grep -E 'ready|GRAB|AIRBOT|grasp_z|push|CENTER|APPROACH|cam=' /tmp/cup_stereo_distance.log | tail -25 || true
echo "==== status ===="
cat /tmp/cup_seek_status.json 2>/dev/null || true
echo
echo "==== env check ===="
PID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
if [ -n "$PID" ]; then
  tr '\0' '\n' < /proc/"$PID"/environ | grep -E 'AIRBOT_GRASP_|AIRBOT_CENTER_|AIRBOT_CAM_|FOLLOW_ONLY|R_TCP' | sort
fi
echo DONE
