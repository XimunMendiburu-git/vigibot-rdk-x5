#!/usr/bin/env bash
set -euo pipefail
echo "=== ping arm ==="
ping -c 2 -W 1 192.168.25.201 || true
echo "=== port 50071 ==="
timeout 2 bash -c 'echo >/dev/tcp/192.168.25.201/50071' && echo OPEN || echo CLOSED
echo "=== try readonly ==="
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
export AIRBOT_DRY_RUN=0
export AIRBOT_HOST=192.168.25.201
export AIRBOT_PORT=50071
export AIRBOT_CLIENT_NAME="rdk-mouth-probe-$$"
python3 - <<'PY'
import os,sys,time
sys.path.insert(0,"/home/sunrise")
sys.path.insert(0,"/home/sunrise/vigibot-airbot/scripts")
sys.path.insert(0,"/home/sunrise/vigibot-airbot/third_party")
from airbot.driver import AirbotArm
arm=AirbotArm(client_name=os.environ["AIRBOT_CLIENT_NAME"])
try:
    st=arm.connect(timeout_s=6.0)
    print("OK", arm.to_dict())
    arm.close()
except Exception as e:
    print("FAIL", type(e).__name__, e)
PY