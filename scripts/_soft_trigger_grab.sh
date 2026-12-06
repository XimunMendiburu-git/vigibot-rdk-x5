#!/bin/bash
# Soft mouth-flag trigger for cup grab path. Assumes cup node already in grab mode.
set -u
export HOME=/home/sunrise

echo "=== BEFORE ==="
cat /tmp/cup_seek_status.json 2>/dev/null || echo NO_STATUS
echo

# Clear ESTOP only; do not touch USB devices.
rm -f /tmp/airbot_estop.flag
# Rising edge on flag watcher
rm -f /tmp/mouth_open_alert.flag
sleep 0.6
printf '%s\n' '{"src":"soft_trigger_grab","ts":1}' >/tmp/mouth_open_alert.flag
echo "flag pulsed"

sleep 10
echo "=== AFTER 10s ==="
cat /tmp/cup_seek_status.json 2>/dev/null || echo NO_STATUS
echo
curl -sS --max-time 2 http://127.0.0.1:8011/status || true
echo
echo "=== LOG ==="
grep -E 'YOLO seek|arm lease|AIRBOT ready|mode=GRAB|enter approach|enter grasp|grasp result|mouth_flag|BOUCHE|servo|acquire_control' /tmp/cup_stereo_distance.log 2>/dev/null | tail -40 || true
echo
echo "=== USB0/PORTS ==="
ip -br addr show usb0 || true
ss -ltn | awk '/:8000|:8011|:8012|:8014/ {print}'
echo DONE_TRIGGER
