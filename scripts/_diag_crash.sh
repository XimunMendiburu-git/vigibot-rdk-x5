#!/usr/bin/env bash
set +e
echo "=== time ==="
date -Iseconds
echo "=== procs ==="
ps -ef | grep -E 'cup_stereo_distance|mouth_open_alert|gemini_bridge_960|mono2d_body|face_landmarks_detection|hobot_codec|websocket|orbbec_camera|component_container|nginx' | grep -v grep
echo "=== ports ==="
ss -lntp 2>/dev/null | grep -E ':8000|:8011|:8012' || netstat -lntp 2>/dev/null | grep -E ':8000|:8011|:8012'
echo "=== status ==="
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
echo "=== cup json ==="
cat /tmp/cup_seek_status.json 2>/dev/null; echo
echo "=== snap 8012 ==="
curl -s --max-time 3 -o /tmp/snap_crash.jpg -w 'http=%{http_code} bytes=%{size_download}\n' http://127.0.0.1:8012/snapshot.jpg
ls -la /tmp/snap_crash.jpg 2>/dev/null
echo "=== flags ==="
ls -la /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag 2>&1
echo "=== trace ==="
tail -20 /tmp/yolo_flux_trace.log 2>/dev/null
echo "=== cup tail ==="
tail -25 /tmp/cup_stereo_distance.log
echo "=== camera topics? ==="
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
timeout 3 ros2 topic hz /camera/color/image_raw 2>&1 | head -5
timeout 3 ros2 topic hz /image 2>&1 | head -5
echo "=== cpu ==="
ps -eo pid,pcpu,comm,args --sort=-pcpu | head -10
