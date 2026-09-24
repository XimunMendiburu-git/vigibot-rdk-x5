#!/usr/bin/env bash
set -u
for f in vigi-portal.py clientrobotpi.js vigi-encode-rdk.sh vigi-encode-yolo.sh vigi-encode-pose.sh; do
  sed -i 's/\r$//' "/tmp/$f"
done
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py
cp /tmp/clientrobotpi.js /usr/local/vigiclient/clientrobotpi.js
cp /tmp/vigi-encode-rdk.sh /usr/local/vigiclient/vigi-encode-rdk.sh
cp /tmp/vigi-encode-yolo.sh /usr/local/vigiclient/vigi-encode-yolo.sh
cp /tmp/vigi-encode-pose.sh /usr/local/vigiclient/vigi-encode-pose.sh
chmod +x /usr/local/vigiclient/vigi-encode-*.sh

# Kill every camera encoder; Vigibot will start the one from Hardware config.
while read -r pid cmd; do
  case "$cmd" in
    */usr/local/vigiclient/vigi-encode-*)
      kill "$pid" 2>/dev/null || true
      ;;
  esac
done < <(pgrep -a vigi-encode || true)
sleep 1

systemctl restart vigi-portal
systemctl restart vigiclient
sleep 12
echo '=== encoders ==='
pgrep -a vigi-encode || echo NONE
echo '=== sockets ==='
ss -tnp | grep -E '8043|8050' || true
echo '=== svc ==='
systemctl is-active vigiclient vigi-portal
