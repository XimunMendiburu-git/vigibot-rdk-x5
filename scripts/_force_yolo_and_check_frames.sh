#!/bin/bash
# Force YOLO seek via mouth flag and verify snapshot frames change over time.
set -e
rm -f /tmp/mouth_open_alert.flag
sleep 0.5
# Arm + trigger
touch /tmp/mouth_open_alert.flag
echo "flag touched at $(date -Iseconds)"
# Wait for YOLO phase
for i in $(seq 1 30); do
  phase=$(python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")).get("phase"))' 2>/dev/null || echo "?")
  echo "t=${i}s phase=$phase"
  if [ "$phase" = "yolo_seek" ] || [ "$phase" = "stereo_depth" ] || [ "$phase" = "cup_found" ]; then
    break
  fi
  sleep 1
done
echo "=== sample 8 snapshots 200ms apart ==="
prev=""
changed=0
for i in $(seq 1 8); do
  curl -s -o /tmp/_yolo_f$i.jpg "http://127.0.0.1:8012/snapshot.jpg?ts=$(date +%s%N)"
  md5=$(md5sum /tmp/_yolo_f$i.jpg | awk '{print $1}')
  sz=$(wc -c </tmp/_yolo_f$i.jpg)
  echo "frame$i size=$sz md5=$md5"
  if [ -n "$prev" ] && [ "$md5" != "$prev" ]; then
    changed=$((changed+1))
  fi
  prev=$md5
  sleep 0.2
done
echo "distinct_transitions=$changed (expect >=1 if live)"
curl -s http://127.0.0.1:8011/status; echo
cat /tmp/cup_seek_status.json; echo
tail -n 8 /tmp/yolo_flux_trace.log
