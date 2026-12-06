#!/bin/bash
echo "=== procs ==="
pgrep -af 'cup_stereo|mouth_open|mono2d|face_landmark|gemini_bridge|orbbec' | grep -v pgrep | head -40
echo
echo "=== status ==="
cat /tmp/cup_seek_status.json 2>/dev/null; echo
curl -s http://127.0.0.1:8011/status 2>/dev/null; echo
echo
echo "=== flux trace (last 30) ==="
tail -n 30 /tmp/yolo_flux_trace.log 2>/dev/null
echo
echo "=== cup log (last 60) ==="
tail -n 60 /tmp/cup_stereo_distance.log 2>/dev/null
echo
echo "=== mouth log (last 30) ==="
tail -n 30 /tmp/mouth_open_alert.log 2>/dev/null
echo
echo "=== dmesg / OOM hints ==="
dmesg -T 2>/dev/null | tail -n 20 | grep -iE 'kill|oom|python|bpu|fault' || true
ls -la /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag 2>/dev/null || true
