#!/usr/bin/env bash
set -u
sed -i 's/\r$//' /tmp/vigi-encode-pose.sh /tmp/vigi-portal.py
cp /tmp/vigi-encode-pose.sh /usr/local/vigiclient/vigi-encode-pose.sh
chmod +x /usr/local/vigiclient/vigi-encode-pose.sh
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py

# Free CSI from the 800 kbps preview.
while read -r pid cmd; do
  case "$cmd" in
    *"/usr/local/vigiclient/vigi-encode-x264 640 480 15 800000"*)
      kill "$pid" 2>/dev/null || true
      ;;
  esac
done < <(pgrep -a vigi-encode || true)
sleep 2

systemctl restart vigi-portal

export VIGI_PORT=8043
export VIGI_TAP_PORT=8050
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib
# Match Hardware camera source 2; binary caps to 640x480@15.
nohup /usr/local/vigiclient/vigi-encode-pose.sh 640 480 15 1500000 \
  >/tmp/vigi-pose.log 2>&1 &
sleep 8
echo '=== encoders ==='
pgrep -a vigi-encode || echo NONE
echo '=== log ==='
tail -20 /tmp/vigi-pose.log
echo '=== sockets ==='
ss -tnp | grep -E '8043|8050' || true
