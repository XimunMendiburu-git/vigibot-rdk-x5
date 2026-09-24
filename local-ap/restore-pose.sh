#!/usr/bin/env bash
set -u
sed -i 's/\r$//' /tmp/vigi-portal.py
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py

# Drop the degraded preview so CSI and :8043 are free for pose.
while read -r pid cmd; do
  case "$cmd" in
    *"/usr/local/vigiclient/vigi-encode-x264 640 480 15 800000"*)
      kill "$pid" 2>/dev/null || true
      ;;
  esac
done < <(pgrep -a vigi-encode || true)

systemctl restart vigi-portal
systemctl restart vigiclient
sleep 10
echo '=== encoders ==='
pgrep -a vigi-encode || echo NONE
echo '=== sockets ==='
ss -tnp | grep -E '8043|8050' || true
echo '=== svc ==='
systemctl is-active vigiclient vigi-portal
