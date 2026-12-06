#!/bin/bash
set +e
echo "=== ports ==="
ss -ltn | grep -E ':8000|:8001|:8011|:8080|:5555|:9001' || true

echo "=== procs ==="
pgrep -af 'mipi_cam|nginx|websocket|hobot_codec|face_landmarks|mono2d|mouth_open' | head -40

echo "=== video/media ==="
ls -la /dev/video* /dev/media* 2>/dev/null || echo none

echo "=== nginx conf / listen ==="
NGINX_ROOT=/opt/tros/humble/lib/websocket/webservice
ls -la "$NGINX_ROOT/conf" 2>/dev/null | head
grep -REn 'listen|proxy_pass|websocket|ws' "$NGINX_ROOT/conf" 2>/dev/null | head -40

echo "=== curl local UI ==="
curl -sS -o /dev/null -w 'index:%{http_code}\n' --max-time 3 http://127.0.0.1:8000/TogetheROS/ || echo fail_index
curl -sS -o /dev/null -w 'root:%{http_code}\n' --max-time 3 http://127.0.0.1:8000/ || echo fail_root

echo "=== ros topics (image related) ==="
set +u
source /opt/tros/humble/setup.bash >/dev/null 2>&1
set -u
timeout 8 ros2 topic list 2>/dev/null | grep -iE 'image|hbmem|codec|websocket|face' || echo no_topics

echo "=== hz image/hbmem ==="
timeout 5 ros2 topic hz /hbmem_img 2>&1 | head -6
timeout 5 ros2 topic hz /image 2>&1 | head -6
timeout 5 ros2 topic info /image 2>&1 | head -20
timeout 5 ros2 topic info /hbmem_img 2>&1 | head -20

echo "=== mipi / face log errors ==="
tail -n 80 /tmp/face_landmarks_launch.log 2>/dev/null | grep -iE 'error|fail|died|websocket|image|warn' | tail -40

echo "=== websocket process args ==="
ps -ef | grep -E 'websocket|hobot_codec' | grep -v grep

echo "=== inject overlay present? ==="
grep -n mouth-open-overlay /opt/tros/humble/lib/websocket/webservice/html/TogetheROS/index.html 2>/dev/null | head -5

echo "=== status 8011 ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
