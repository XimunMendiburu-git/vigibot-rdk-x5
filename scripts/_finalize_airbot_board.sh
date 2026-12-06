#!/bin/bash
set -euo pipefail
sed -i 's/\r$//' /home/sunrise/_restart_cup_prod.sh /home/sunrise/cup_stereo_distance.py /home/sunrise/mouth_open_alert.py /home/sunrise/airbot/*.py || true
bash /home/sunrise/_restart_mouth_inject.sh
bash /home/sunrise/_restart_cup_prod.sh
sleep 2
python3 - <<'PY'
import ast
ast.parse(open("/home/sunrise/cup_stereo_distance.py", encoding="utf-8").read())
print("cup syntax OK")
import airbot
from airbot.driver import AirbotArm
print("airbot import OK", airbot.__file__)
PY
grep -n 'PHASE_APPROACH\|_enter_approach\|AIRBOT_ENABLE' /home/sunrise/cup_stereo_distance.py | head -25
echo '--- status ---'
curl -s http://127.0.0.1:8011/status; echo
cat /tmp/cup_seek_status.json; echo
tail -n 15 /tmp/cup_stereo_distance.log
