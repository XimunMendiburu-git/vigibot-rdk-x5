#!/usr/bin/env bash
set -u
# Stop every SP encoder/wrapper so mipi_cam can probe SC230AI.
while read -r pid cmd; do
  case "$cmd" in
    *restart-stereonet*|*apply-stereonet*) ;;
    *vigi-encode-x264\ --stdin*) ;;
    *vigi-encode*|*vigi-boot-video*)
      kill -9 "$pid" 2>/dev/null || true
      ;;
  esac
done < <(ps -eo pid=,args=)
pkill -9 -f '/usr/local/vigiclient/vigi-encode-pose.sh' 2>/dev/null || true
pkill -9 -f '/usr/local/vigiclient/vigi-encode-stereo 1' 2>/dev/null || true
pkill -9 -f 'vigi-stereo-bridge.py' 2>/dev/null || true
pkill -9 -f 'stereonet_model_node' 2>/dev/null || true
pkill -9 -f '/opt/tros/humble/lib/mipi_cam/mipi_cam' 2>/dev/null || true
sleep 3
echo '--- after kill ---'
pgrep -a vigi-encode || echo NONE
echo '--- i2c6 ---'
i2cdetect -y 6 2>/dev/null | head -8
echo '--- i2c4 ---'
i2cdetect -y 4 2>/dev/null | head -8

export VIGI_PORT=8043 VIGI_TAP_PORT=8050 LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib
nohup /usr/local/vigiclient/vigi-encode-stereo.sh 640 480 15 1500000 \
  >/tmp/vigi-stereo.log 2>&1 &
sleep 20
echo '--- enc ---'
pgrep -a vigi-encode || echo NONE
echo '--- ros ---'
pgrep -af 'stereonet_model|mipi_cam' || true
echo '--- log ---'
tail -25 /tmp/vigi-stereo.log
echo '--- ss ---'
ss -tn | grep -E '8043|8050' || true
