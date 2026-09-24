#!/usr/bin/env bash
set -euo pipefail
sed -i 's/\r$//' /tmp/vigi-portal.py
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py
systemctl restart vigi-portal
sleep 2
systemctl is-active vigi-portal
curl -sS --max-time 3 http://127.0.0.1/api/status
echo
