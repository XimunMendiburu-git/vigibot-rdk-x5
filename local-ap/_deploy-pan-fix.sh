#!/usr/bin/env bash
set -euo pipefail
cp /tmp/control.js /usr/local/vigiclient/local-ap/static/control.js
# portal unchanged for this fix — control.js only
systemctl restart vigi-portal
sleep 2
systemctl is-active vigi-portal
grep -n 'LOOK_GAIN\|LOOK_MIN_STEP\|lookAxisStep' /usr/local/vigiclient/local-ap/static/control.js | head -20
