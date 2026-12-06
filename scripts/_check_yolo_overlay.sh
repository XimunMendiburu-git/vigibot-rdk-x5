#!/bin/bash
echo "=== overlay.js poll fix ==="
curl -s http://127.0.0.1:8011/overlay.js | grep -n 'Always poll\|startYoloPoll\|setInterval(pullYoloFrame\|snapshot.jpg\|hideNative\|mouth-yolo-main' | head -40
echo
echo "=== snapshot 8012 ==="
curl -s -o /tmp/_snap1.jpg -w "code=%{http_code} size=%{size_download}\n" "http://127.0.0.1:8012/snapshot.jpg?ts=$(date +%s)"
ls -la /tmp/_snap1.jpg 2>/dev/null || true
echo
echo "=== status ==="
curl -s http://127.0.0.1:8011/status; echo
cat /tmp/cup_seek_status.json; echo
echo
echo "=== procs ==="
pgrep -af 'cup_stereo|mouth_open|yolo' | grep -v pgrep || true
