#!/usr/bin/env bash
set -u
sed -i 's/\r$//' /tmp/vigi-encode-stereo.sh /tmp/vigi-stereo-bridge.py
cp /tmp/vigi-encode-stereo.sh /usr/local/vigiclient/vigi-encode-stereo.sh
cp /tmp/vigi-stereo-bridge.py /usr/local/vigiclient/vigi-stereo-bridge.py
chmod +x /usr/local/vigiclient/vigi-encode-stereo.sh /usr/local/vigiclient/vigi-stereo-bridge.py

while read -r pid cmd; do
  case "$cmd" in
    *fix-stereo-dup*) ;;
    *vigi-encode-stereo*|*vigi-stereo-bridge*|*vigi-encode-x264\ --stdin*|\
    *stereonet_model*|*mipi_cam_dual*|*mipi_cam\ --ros*)
      kill -9 "$pid" 2>/dev/null || true
      ;;
  esac
done < <(ps -eo pid=,args=)
rm -f /tmp/vigi-stereo.lock /tmp/vigi-stereo.pgid
sleep 2

export VIGI_PORT=8043 VIGI_TAP_PORT=8050 LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib
nohup /usr/local/vigiclient/vigi-encode-stereo.sh 640 480 10 800000 \
  >/tmp/vigi-stereo.log 2>&1 &
sleep 14
echo '=== enc ==='
pgrep -a vigi-encode || echo NONE
echo '=== stereo count ==='
pgrep -c -f stereonet_model_node || echo 0
pgrep -c -f vigi-stereo-bridge || echo 0
pgrep -c -f '/mipi_cam/mipi_cam' || echo 0
echo '=== log ==='
tail -15 /tmp/vigi-stereo.log
echo '=== ss ==='
ss -tn | grep -E '8043|8050' || true
