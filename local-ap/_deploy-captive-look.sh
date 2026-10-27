#!/usr/bin/env bash
set -euo pipefail
cp /tmp/dnsmasq-ap.conf /usr/local/vigiclient/local-ap/dnsmasq-ap.conf
cp /tmp/control.js /usr/local/vigiclient/local-ap/static/control.js
systemctl restart vigi-portal
systemctl restart vigi-ap
sleep 3
systemctl is-active vigi-portal vigi-ap
echo "=== dns ==="
grep -E 'address=|dhcp-option=6|no-resolv|server=' /run/vigi-ap-dnsmasq.conf 2>/dev/null || true
echo "=== control.js ==="
grep -n 'LOOK_GAIN\|lookRate\|b = ny\|tickLookSetpoints' /usr/local/vigiclient/local-ap/static/control.js | head -15
