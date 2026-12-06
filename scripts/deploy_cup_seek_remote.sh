#!/usr/bin/env bash
# Run ON the board after scp of scripts into /home/sunrise/
set -eo pipefail
chmod +x \
  /home/sunrise/mouth_open_alert.py \
  /home/sunrise/start_mouth_open_alert.sh \
  /home/sunrise/inject_mouth_overlay.sh \
  /home/sunrise/cup_stereo_distance.py \
  /home/sunrise/start_stereo_cup_pipeline.sh \
  /home/sunrise/start_cup_seek.sh

# Restart mouth overlay HTTP + node
if [ -f /tmp/mouth_open_alert.pid ]; then
  OLD=$(cat /tmp/mouth_open_alert.pid || true)
  if [ -n "$OLD" ]; then
    kill "$OLD" 2>/dev/null || true
    sleep 1
    kill -9 "$OLD" 2>/dev/null || true
  fi
fi
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
rm -f /tmp/mouth_open_alert.pid
bash /home/sunrise/start_mouth_open_alert.sh
sleep 1
echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh || true

# Restart cup seek
if [ -f /tmp/cup_stereo_distance.pid ]; then
  OLD=$(cat /tmp/cup_stereo_distance.pid || true)
  if [ -n "$OLD" ]; then
    kill "$OLD" 2>/dev/null || true
    sleep 1
    kill -9 "$OLD" 2>/dev/null || true
  fi
fi
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag
bash /home/sunrise/start_cup_seek.sh
sleep 2

echo "==== mouth status ===="
curl -sS --max-time 2 http://127.0.0.1:8011/status || echo "status curl failed"
echo
echo "==== pgrep ===="
pgrep -af 'mouth_open_alert|cup_stereo_distance' || true
echo "==== cup log ===="
tail -15 /tmp/cup_stereo_distance.log || true
echo "==== mouth log ===="
tail -10 /tmp/mouth_open_alert.log || true
