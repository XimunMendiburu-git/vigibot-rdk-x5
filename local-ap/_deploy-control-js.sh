#!/usr/bin/env bash
set -euo pipefail
cp /tmp/control.js /usr/local/vigiclient/local-ap/static/control.js
systemctl restart vigi-portal || true
sleep 1
systemctl is-active vigi-portal
curl -sS -o /dev/null -w "control.js %{http_code}\n" http://127.0.0.1/control.js
grep -n "state.turn,\|Robot wiring" /usr/local/vigiclient/local-ap/static/control.js | head -5
