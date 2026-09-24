#!/usr/bin/env bash
set -euo pipefail
sed -i 's/\r$//' /tmp/vigi-portal.py /tmp/control.html /tmp/control.js /tmp/style.css
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py
cp /tmp/control.html /tmp/control.js /tmp/style.css /usr/local/vigiclient/local-ap/static/
systemctl restart vigi-portal
sleep 1
systemctl is-active vigi-portal
ss -tn | grep 8050 || true
strings /usr/local/vigiclient/vigi-encode-pose | grep 'vigi tap' || true
curl -sS http://127.0.0.1/api/status
echo
command -v ffmpeg
