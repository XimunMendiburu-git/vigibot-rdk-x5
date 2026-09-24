#!/usr/bin/env bash
set -euo pipefail
DST=/usr/local/vigiclient/local-ap
sed -i 's/\r$//' /tmp/vigi-portal.py /tmp/index.html /tmp/control.html \
  /tmp/style.css /tmp/portal.js /tmp/control.js /tmp/theme.js
cp /tmp/vigi-portal.py "$DST/vigi-portal.py"
cp /tmp/index.html /tmp/control.html /tmp/style.css /tmp/portal.js \
  /tmp/control.js /tmp/theme.js "$DST/static/"
systemctl restart vigi-portal
sleep 1
systemctl is-active vigi-portal
curl -sS -o /dev/null -w "%{http_code}" http://127.0.0.1/
echo
curl -sS -o /dev/null -w "%{http_code}" http://127.0.0.1/theme.js
echo
