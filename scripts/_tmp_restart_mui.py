from pathlib import Path
Path("/tmp/restart_mui.sh").write_text("""#!/bin/bash
export AIRBOT_CAM_MODE=tcp
export AIRBOT_CAM_PRESET=gemini_wrist_v1
export AIRBOT_CAM_SX=-1.0
export AIRBOT_CAM_SY=1.0
export AIRBOT_CAM_SZ=1.0
export AIRBOT_FORCE_LIVE=1
export AIRBOT_DRY_RUN=0
export AIRBOT_UI_PORT=8014
cp -f /home/sunrise/airbot_manual_ui.py /home/sunrise/vigibot-airbot/scripts/airbot_manual_ui.py
mkdir -p /home/sunrise/vigibot-airbot/scripts/airbot /home/sunrise/airbot
cp -f /home/sunrise/airbot/*.py /home/sunrise/vigibot-airbot/scripts/airbot/ 2>/dev/null || true
if [ -f /tmp/airbot_manual_ui.pid ]; then
  kill $(cat /tmp/airbot_manual_ui.pid) 2>/dev/null || true
fi
sleep 1
fuser -k 8014/tcp 2>/dev/null || true
sleep 1
export PYTHONPATH=/home/sunrise:/home/sunrise/vigibot-airbot/scripts:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}
nohup python3 -u /home/sunrise/airbot_manual_ui.py >/tmp/airbot_manual_ui.log 2>&1 &
echo $! >/tmp/airbot_manual_ui.pid
sleep 3
curl -s --max-time 3 http://127.0.0.1:8014/api/status
echo
tail -15 /tmp/airbot_manual_ui.log
""")
print("ok")