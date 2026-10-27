#!/usr/bin/env bash
set -euo pipefail
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py
cp /tmp/control.js /usr/local/vigiclient/local-ap/static/control.js
cp /tmp/run-ap.sh /usr/local/vigiclient/local-ap/run-ap.sh
cp /tmp/dnsmasq-ap.conf /usr/local/vigiclient/local-ap/dnsmasq-ap.conf
cp /tmp/rdk-pigpio.js /usr/local/vigiclient/rdk-pigpio.js
chmod +x /usr/local/vigiclient/local-ap/run-ap.sh
sed -i 's/\r$//' /usr/local/vigiclient/local-ap/run-ap.sh \
  /usr/local/vigiclient/local-ap/dnsmasq-ap.conf \
  /usr/local/vigiclient/rdk-pigpio.js \
  /usr/local/vigiclient/local-ap/vigi-portal.py || true

systemctl restart vigiclient
sleep 2
systemctl restart vigi-portal
systemctl restart vigi-ap
sleep 3
echo "=== status ==="
systemctl is-active vigiclient vigi-portal vigi-ap
ls -l /run/vigi-gpio.sock || echo "NO_SOCK"
echo "=== nat ==="
iptables -t nat -S POSTROUTING | head -5 || true
echo "=== dns ==="
grep -E 'server=|address=|dhcp-option=6' /run/vigi-ap-dnsmasq.conf 2>/dev/null | head -20 || true
echo "=== ffmpeg in portal ==="
grep -n 'fast_bilinear\|flush_packets\|vigi-local-drive' /usr/local/vigiclient/local-ap/vigi-portal.py | head -10
echo "=== pigpio lock ==="
grep -n 'localDriveActive\|vigi-local-drive' /usr/local/vigiclient/rdk-pigpio.js | head -10
