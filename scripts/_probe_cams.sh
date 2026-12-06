#!/usr/bin/env bash
set -eu
echo "=== video nodes ==="
ls -la /dev/video* 2>/dev/null || echo none
echo "=== v4l2 ==="
v4l2-ctl --list-devices 2>/dev/null || echo no-v4l2-ctl
echo "=== usb ==="
lsusb || true
echo "=== ffmpeg ==="
which ffmpeg; ffmpeg -hide_banner -f v4l2 -list_formats all -i /dev/video0 2>&1 | head -30 || true
echo "=== orbbec procs ==="
ps aux | grep -iE 'orbbec|gemini|ob_' | grep -v grep || true
echo "=== media ==="
ls /sys/class/video4linux 2>/dev/null || true
for d in /dev/video*; do
  echo "-- $d"
  v4l2-ctl -d "$d" --all 2>/dev/null | head -20 || true
done
