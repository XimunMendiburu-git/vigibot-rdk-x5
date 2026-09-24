#!/usr/bin/env bash
set -euo pipefail
sed -i 's/\r$//' /tmp/vigi-portal.py
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py
# Free CSI: stop portal local encoder and stuck pose so Vigibot can reopen the camera.
kill $(pgrep -f 'vigi-encode-x264 640 480 15 800000') 2>/dev/null || true
kill $(pgrep -x vigi-encode-pose) 2>/dev/null || true
sleep 1
systemctl restart vigi-portal
sleep 2
echo --- after ---
pgrep -a vigi-encode || echo NONE
systemctl is-active vigiclient vigi-portal
