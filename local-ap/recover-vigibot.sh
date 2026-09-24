#!/usr/bin/env bash
# Free CSI from the local portal preview and restart Vigibot video.
set -u
sed -i 's/\r$//' /tmp/vigi-portal.py
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py

# Kill only the portal preview encoder (800 kbps local), not SSH.
while read -r pid cmd; do
  case "$cmd" in
    *"/usr/local/vigiclient/vigi-encode-x264 640 480 15 800000"*)
      kill "$pid" 2>/dev/null || true
      ;;
  esac
done < <(pgrep -a vigi-encode || true)

systemctl restart vigi-portal
systemctl restart vigiclient
sleep 8
echo '=== after ==='
pgrep -a vigi-encode || echo NONE
ss -ltn | grep -E '8043|8050' || true
systemctl is-active vigiclient vigi-portal
