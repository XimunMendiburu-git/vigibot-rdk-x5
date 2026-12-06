#!/usr/bin/env bash
set -eu
pkill -9 -f mouth_open_alert.py 2>/dev/null || true
pkill -9 -f cup_stereo_distance.py 2>/dev/null || true
pkill -9 -f face_gemini 2>/dev/null || true
pkill -9 -f hobot_codec 2>/dev/null || true
pkill -9 -f mono2d 2>/dev/null || true
pkill -9 -f mipi_cam 2>/dev/null || true
pkill -9 -f gemini_bridge 2>/dev/null || true
pkill -9 -f vigi-encode-x264 2>/dev/null || true
pkill -9 -f vigi-boot-video 2>/dev/null || true
sleep 2
systemctl restart vigiclient
sleep 12
echo "=== procs ==="
ps -eo pid,args | grep -E 'vigi-encode-x264|clientrobot' | grep -v grep || true
echo "=== net ==="
ss -tnp | grep 94.23 || echo NONE
echo "=== log ==="
tail -15 /var/log/vigiclient.log || true
