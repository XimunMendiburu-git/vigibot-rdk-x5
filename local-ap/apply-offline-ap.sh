#!/usr/bin/env bash
set -euo pipefail
TARGET=/usr/local/vigiclient/local-ap
sed -i 's/\r$//' /tmp/vigi-portal.py /tmp/run-ap.sh /tmp/stop-ap.sh \
  /tmp/nm-unmanaged.conf /tmp/vigi-ap.service /tmp/vigi-portal.service \
  /tmp/apply-offline-ap.sh 2>/dev/null || true
cp /tmp/vigi-portal.py "${TARGET}/vigi-portal.py"
cp /tmp/run-ap.sh /tmp/stop-ap.sh /tmp/nm-unmanaged.conf "${TARGET}/"
chmod +x "${TARGET}/run-ap.sh" "${TARGET}/stop-ap.sh"
cp /tmp/nm-unmanaged.conf /etc/NetworkManager/conf.d/99-vigi-ap.conf
nmcli general reload 2>/dev/null || true
cp /tmp/vigi-ap.service /tmp/vigi-portal.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable vigi-ap.service vigi-portal.service
# Do not touch vigiclient — AP/portal must live without it.
systemctl restart vigi-ap
systemctl restart vigi-portal
sleep 2
systemctl is-active vigi-ap vigi-portal vigiclient || true
curl -sS --max-time 3 http://127.0.0.1/api/status || true
echo
iw dev 2>/dev/null | grep -E 'Interface|ssid|type' || true
