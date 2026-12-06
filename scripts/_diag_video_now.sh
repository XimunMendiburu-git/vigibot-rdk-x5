#!/usr/bin/env bash
set -eu
echo "=== service/log ==="
systemctl is-active vigiclient
tail -30 /var/log/vigiclient.log || true
echo "=== procs ==="
ps aux | grep -E 'vigi-encode|clientrobot|vigi-boot|rdk-gpio' | grep -v grep || true
echo "=== ports ==="
ss -ltnp | grep -E '8043|8050' || true
ss -tnp | grep -E '94.23|8043' || true
echo "=== camera env ==="
cat /run/vigi-camera.env 2>/dev/null || true
echo "=== encoder stderr sample ==="
# Kill current enc and run short capture to /tmp dump
pkill -9 -f vigi-encode-x264 2>/dev/null || true
pkill -9 -f vigi-boot-video 2>/dev/null || true
sleep 1
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}
export VIGI_CAM_KIND=mono VIGI_ENCODE_W=320 VIGI_ENCODE_H=240 VIGI_ENCODE_FPS=5
export VIGI_ENCODE_BR=100000 VIGI_X264_PRESET=ultrafast VIGI_PORT=8043
export VIGI_DUMP_PATH=/tmp/vigi_probe.h264
rm -f /tmp/vigi_probe.h264
# Start a tiny TCP sink so encoder can connect
timeout 12 bash -c '
  nc -l -p 8043 -q 1 > /tmp/vigi_probe_nc.h264 &
  NP=$!
  sleep 0.5
  /usr/local/vigiclient/vigi-encode-x264 320 240 5 100000 0 > /tmp/enc_out.txt 2>/tmp/enc_err.txt &
  EP=$!
  sleep 8
  kill $EP $NP 2>/dev/null || true
  wait 2>/dev/null || true
' || true
echo "--- enc_err ---"
tail -60 /tmp/enc_err.txt 2>/dev/null || true
echo "--- sizes ---"
ls -la /tmp/vigi_probe.h264 /tmp/vigi_probe_nc.h264 2>/dev/null || true
wc -c /tmp/vigi_probe_nc.h264 2>/dev/null || true
echo "=== restart vigi properly ==="
systemctl restart vigiclient
sleep 10
ps aux | grep vigi-encode-x264 | grep -v grep || echo NOENC
ss -tnp | grep -E '94.23|8043' || true
tail -15 /var/log/vigiclient.log
