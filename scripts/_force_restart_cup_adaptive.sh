#!/usr/bin/env bash
set -euo pipefail
tr -d '\r' < /tmp/cup_stereo_distance.py > /home/sunrise/cup_stereo_distance.py
cp -a /home/sunrise/cup_stereo_distance.py /home/sunrise/vigibot-airbot/scripts/cup_stereo_distance.py 2>/dev/null || true
tr -d '\r' < /tmp/start_cup_seek.sh > /home/sunrise/start_cup_seek.sh
chmod +x /home/sunrise/start_cup_seek.sh
tr -d '\r' < /tmp/ui_restart_pipeline.sh > /home/sunrise/ui_restart_pipeline.sh
chmod +x /home/sunrise/ui_restart_pipeline.sh
cp -a /home/sunrise/ui_restart_pipeline.sh /home/sunrise/vigibot-airbot/scripts/ui_restart_pipeline.sh 2>/dev/null || true
tr -d '\r' < /tmp/grasp_sequence.py > /home/sunrise/airbot/grasp_sequence.py
tr -d '\r' < /tmp/visual_servo.py > /home/sunrise/airbot/visual_servo.py
cp -a /home/sunrise/airbot/grasp_sequence.py /home/sunrise/airbot/visual_servo.py \
  /home/sunrise/vigibot-airbot/scripts/airbot/ 2>/dev/null || true

pkill -9 -f /home/sunrise/cup_stereo_distance.py || true
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag
sleep 1
bash /home/sunrise/start_cup_seek.sh
sleep 2
PID=$(pgrep -n -f /home/sunrise/cup_stereo_distance.py || true)
echo "cup_pid=$PID"
if [ -n "$PID" ]; then
  tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_Z|AIRBOT_GRASP_PUSH|AIRBOT_GRASP_RETREAT|AIRBOT_CAM_SX|AIRBOT_CENTER_CONFIRM' | sort
fi
grep -c adaptive_push /home/sunrise/airbot/grasp_sequence.py
grep -c start_cup_seek /home/sunrise/ui_restart_pipeline.sh
curl -sS --max-time 2 -o /dev/null -w 'ports 8014=%{http_code}\n' http://127.0.0.1:8014/ || true
curl -sS --max-time 2 -o /dev/null -w 'ports 8012=%{http_code}\n' http://127.0.0.1:8012/ || true
PYTHONPATH=/home/sunrise python3 - <<'PY'
from airbot.grasp_sequence import GraspSequence
class D: pass
gs = GraspSequence(D())
print('push@25', round(gs.adaptive_push_m(0.25)*100,1))
print('push@29', round(gs.adaptive_push_m(0.29)*100,1))
print('push@31', round(gs.adaptive_push_m(0.31)*100,1))
print('z_tol_default_env', __import__('os').environ.get('AIRBOT_GRASP_Z_TOL_M'))
PY
echo DONE
