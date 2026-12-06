#!/usr/bin/env bash
set -euo pipefail
sed -i "s/\r$//" /home/sunrise/airbot/driver.py /home/sunrise/vigibot-airbot/scripts/airbot/driver.py /tmp/_restart_cup_live_follow.sh
# stop teleop/vigiclient so camera+arm lease are free
echo sunrise | sudo -S systemctl stop airbot-teleop.service || true
echo sunrise | sudo -S systemctl stop vigiclient.service || true
pkill -9 -f ee_teleop_bridge.py 2>/dev/null || true
pkill -9 -f vigi-encode-gemini 2>/dev/null || true
pkill -9 -f "ffmpeg.*video6" 2>/dev/null || true
touch /tmp/vigi_yield_camera.flag
sleep 2
grep -n "AIRBOT_CLIENT_NAME\|client_name" /home/sunrise/airbot/driver.py | head -8
# probe arm with unique name
PYTHONPATH=/home/sunrise:/home/sunrise/vigibot-airbot/third_party \
AIRBOT_HOST=192.168.25.201 AIRBOT_PORT=50071 AIRBOT_DRY_RUN=0 \
AIRBOT_CLIENT_NAME=rdk-x5-cup-probe \
python3 - <<PY
from airbot.driver import AirbotArm
import time
a=AirbotArm()
print("client_name", a.client_name)
st=a.connect(timeout_s=4.0)
print("connected", st.connected, "dry", a.dry_run, "tcp", [round(x,3) for x in st.tcp])
a.arm()
print("armed", a._armed, a._state.message)
z0=a.read_state().tcp[2]
a.jog_tcp([0.0,0.0,0.008], blocking=False)
time.sleep(0.8)
z1=a.read_state().tcp[2]
print("z0", round(z0,4), "z1", round(z1,4), "dz_mm", round((z1-z0)*1000,1))
a.disarm(); a.close()
print("OK_LIVE")
PY
bash /tmp/_restart_cup_live_follow.sh
