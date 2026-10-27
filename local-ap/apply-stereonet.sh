#!/usr/bin/env bash
set -u
for f in vigi-encode-stereo.sh vigi-stereo-bridge.py vigi-encode-pose.sh vigi-boot-video.sh; do
  sed -i 's/\r$//' "/tmp/$f"
done
cp /tmp/vigi-encode-stereo.sh /usr/local/vigiclient/vigi-encode-stereo.sh
cp /tmp/vigi-stereo-bridge.py /usr/local/vigiclient/vigi-stereo-bridge.py
cp /tmp/vigi-encode-pose.sh /usr/local/vigiclient/vigi-encode-pose.sh
cp /tmp/vigi-boot-video.sh /usr/local/vigiclient/vigi-boot-video.sh
chmod +x /usr/local/vigiclient/vigi-encode-stereo.sh /usr/local/vigiclient/vigi-stereo-bridge.py \
  /usr/local/vigiclient/vigi-encode-pose.sh /usr/local/vigiclient/vigi-boot-video.sh

while read -r pid cmd; do
  case "$cmd" in
    *apply-stereonet*) ;;
    *vigi-encode*|*vigi-stereo*)
      kill "$pid" 2>/dev/null || true
      ;;
  esac
done < <(pgrep -a vigi-encode; pgrep -af vigi-stereo-bridge || true)
sleep 2

export VIGI_PORT=8043 VIGI_TAP_PORT=8050 LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib
nohup /usr/local/vigiclient/vigi-encode-stereo.sh 640 480 15 1500000 \
  >/tmp/vigi-stereo.log 2>&1 &
sleep 22
echo '=== enc ==='
pgrep -a vigi-encode || echo NONE
pgrep -af 'stereonet|mipi_cam|vigi-stereo' || true
echo '=== log ==='
tail -40 /tmp/vigi-stereo.log
echo '=== ss ==='
ss -tnp | grep -E '8043|8050' || true
