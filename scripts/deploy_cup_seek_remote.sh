#!/usr/bin/env bash
# Run ON the board after scp of scripts into /home/sunrise/
# Restarts mouth overlay + cup seek in GRAB mode (mouth → YOLO → approach → prise).
set -eo pipefail
chmod +x \
  /home/sunrise/mouth_open_alert.py \
  /home/sunrise/start_mouth_open_alert.sh \
  /home/sunrise/inject_mouth_overlay.sh \
  /home/sunrise/cup_stereo_distance.py \
  /home/sunrise/start_stereo_cup_pipeline.sh \
  /home/sunrise/start_cup_seek.sh \
  /home/sunrise/_start_mouth_grab.sh \
  /home/sunrise/_verify_mouth_grab.sh 2>/dev/null || true

# Sync airbot package helpers used by grasp
if [ -d /home/sunrise/airbot ]; then
  chmod -R a+rX /home/sunrise/airbot || true
fi

# Free competing arm controllers (do not set ESTOP)
pkill -f 'mouth_approach_ptp.py' 2>/dev/null || true
pkill -f 'ee_teleop_bridge.py' 2>/dev/null || true
rm -f /tmp/airbot_estop.flag /tmp/airbot_manual_ui.active || true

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

# Restart cup seek in grab mode
if [ -f /tmp/cup_stereo_distance.pid ]; then
  OLD=$(cat /tmp/cup_stereo_distance.pid || true)
  if [ -n "$OLD" ]; then
    kill "$OLD" 2>/dev/null || true
    sleep 1
    kill -9 "$OLD" 2>/dev/null || true
  fi
fi
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/mouth_open_alert.flag

export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_AUTO_APPROACH=1
export AIRBOT_FORCE_LIVE=1
export AIRBOT_DRY_RUN=0
export CUP_REQUIRE_MOUTH=1
bash /home/sunrise/start_cup_seek.sh
sleep 2

echo "==== mouth status ===="
curl -sS --max-time 2 http://127.0.0.1:8011/status || echo "status curl failed"
echo
echo "==== pgrep ===="
pgrep -af 'mouth_open_alert|cup_stereo_distance|mouth_approach' || true
echo "==== cup log ===="
grep -E 'ready|follow_only|GRAB|AIRBOT|grasp' /tmp/cup_stereo_distance.log | tail -20 || true
echo "==== mouth log ===="
tail -10 /tmp/mouth_open_alert.log || true
echo "==== usb0 ===="
ip -br addr show usb0 || true
