#!/usr/bin/env bash
set -eu
v4l2-ctl -d /dev/video6 --list-formats-ext 2>&1 | head -80
echo "=== short ffmpeg test to file ==="
pkill -9 -f vigi-encode-x264 2>/dev/null || true
timeout 6 ffmpeg -y -hide_banner -loglevel info \
  -f v4l2 -input_format mjpeg -video_size 640x480 -framerate 10 -i /dev/video6 \
  -frames:v 15 -an -c:v libx264 -profile:v baseline -level 3.1 -pix_fmt yuv420p \
  -preset ultrafast -tune zerolatency -b:v 100k -maxrate 120k -bufsize 50k \
  -g 10 -bf 0 -f h264 /tmp/gemini_test.h264 2>&1 | tail -40
ls -la /tmp/gemini_test.h264
wc -c /tmp/gemini_test.h264
