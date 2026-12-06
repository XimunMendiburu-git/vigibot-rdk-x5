#!/usr/bin/env bash
set -eu
echo "=== log ==="
tail -40 /var/log/vigiclient.log || true
echo "=== procs ==="
ps aux | grep -E 'vigi-encode|clientrobot|vigi-boot' | grep -v grep || true
echo "=== ss ==="
ss -tnp | grep -E '94.23|8043' || true
echo "=== try encode once ==="
pkill -9 -f vigi-encode-x264 2>/dev/null || true
sleep 1
export VIGI_CAM_KIND=mono
export VIGI_ENCODE_W=320 VIGI_ENCODE_H=240 VIGI_ENCODE_FPS=5 VIGI_ENCODE_BR=100000 VIGI_X264_PRESET=ultrafast
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}
timeout 8 /usr/local/vigiclient/vigi-encode-x264 320 240 5 100000 0 2>&1 | head -50 || true
echo "=== restart service ==="
systemctl restart vigiclient
sleep 10
ps aux | grep vigi-encode-x264 | grep -v grep || echo NOENC
tail -20 /var/log/vigiclient.log
ss -tnp | grep 94.23 || echo NONE
