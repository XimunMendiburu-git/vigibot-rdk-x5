#!/bin/bash
# Restart mouth + cup-seek on board (production defaults).
set +e
sed -i 's/\r$//' /home/sunrise/*.py /home/sunrise/*.sh 2>/dev/null
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null
pkill -9 -f 'stereonet_model|mipi_cam|start_stereo_cup' 2>/dev/null
rm -f /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid \
  /tmp/cup_seek_active.flag /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid
sleep 1
export CUP_FORCE_DEMO=0
export CUP_ALLOW_DEMO_FALLBACK=1
bash /home/sunrise/start_mouth_open_alert.sh
bash /home/sunrise/start_cup_seek.sh
sleep 2
echo "==== status ===="
curl -sS --max-time 2 http://127.0.0.1:8011/status
echo
echo "==== procs ===="
pgrep -af 'mouth_open_alert|cup_stereo_distance' || true
