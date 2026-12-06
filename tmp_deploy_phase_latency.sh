#!/bin/bash
# Deploy phase-latency fixes and restart cup_stereo only (keep face/gemini up).
set +e
export HOME=/home/sunrise
cd /home/sunrise

echo "=== pre-status ==="
date
cat /tmp/cup_seek_status.json 2>/dev/null
echo
pgrep -af 'cup_stereo_distance|airbot_manual_ui' | head -10
ss -tlnp 2>/dev/null | grep -E ':(8011|8012|8014|8080)\b' || true

echo "=== install modules ==="
mkdir -p /home/sunrise/airbot /home/sunrise/vigibot-airbot/scripts/airbot
for f in visual_servo.py grasp_sequence.py driver.py; do
  if [ -f "/tmp/_deploy_$f" ]; then
    cp -f "/tmp/_deploy_$f" "/home/sunrise/airbot/$f"
    cp -f "/tmp/_deploy_$f" "/home/sunrise/vigibot-airbot/scripts/airbot/$f"
    echo "installed $f"
  fi
done
if [ -f /tmp/_deploy_cup_stereo_distance.py ]; then
  cp -f /tmp/_deploy_cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
  echo "installed cup_stereo_distance.py"
fi
if [ -f /tmp/_deploy_start_cup_seek.sh ]; then
  cp -f /tmp/_deploy_start_cup_seek.sh /home/sunrise/start_cup_seek.sh
  chmod +x /home/sunrise/start_cup_seek.sh
  echo "installed start_cup_seek.sh"
fi
sed -i 's/\r$//' /home/sunrise/cup_stereo_distance.py /home/sunrise/start_cup_seek.sh \
  /home/sunrise/airbot/*.py /home/sunrise/vigibot-airbot/scripts/airbot/*.py 2>/dev/null
rm -f /home/sunrise/airbot/__pycache__/*.pyc \
  /home/sunrise/vigibot-airbot/scripts/airbot/__pycache__/*.pyc 2>/dev/null

echo "=== syntax check ==="
python3 -m py_compile /home/sunrise/cup_stereo_distance.py \
  /home/sunrise/airbot/visual_servo.py \
  /home/sunrise/airbot/grasp_sequence.py \
  /home/sunrise/airbot/driver.py && echo SYNTAX_OK

echo "=== restart cup via start_cup_seek.sh ==="
# Only cup node — do not tear down face/gemini mid-flight.
if [ -f /tmp/cup_stereo_distance.pid ]; then
  old=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
  if [ -n "$old" ] && kill -0 "$old" 2>/dev/null; then
    kill "$old" 2>/dev/null
    sleep 0.8
    kill -9 "$old" 2>/dev/null
  fi
fi
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null
sleep 0.5
: > /tmp/cup_stereo_distance.log
bash /home/sunrise/start_cup_seek.sh
sleep 2
echo "=== post-status ==="
pgrep -af 'cup_stereo_distance' | head -5
NEW=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
echo "new_pid=$NEW"
if [ -n "$NEW" ] && [ -d "/proc/$NEW" ]; then
  echo "=== env confirm/settle/home ==="
  tr '\0' '\n' < /proc/$NEW/environ | grep -E 'AIRBOT_(GRASP_CONFIRM|CENTER_CONFIRM|GRASP_SETTLE|GRASP_STEP|HOME_|APPROACH_TIMEOUT)' | sort
fi
sleep 2
echo "=== log head ==="
head -n 40 /tmp/cup_stereo_distance.log
echo "=== status ==="
cat /tmp/cup_seek_status.json 2>/dev/null
echo
echo DEPLOY_DONE
