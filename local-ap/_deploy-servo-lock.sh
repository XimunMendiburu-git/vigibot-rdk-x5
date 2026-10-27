#!/usr/bin/env bash
set -euo pipefail
cp /tmp/control.js /usr/local/vigiclient/local-ap/static/control.js
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py
cp /tmp/rdk-pigpio.js /usr/local/vigiclient/rdk-pigpio.js
cp /tmp/encode.conf /etc/systemd/system/vigiclient.service.d/encode.conf
systemctl daemon-reload
systemctl restart vigi-portal
systemctl restart vigiclient
sleep 3
systemctl is-active vigi-portal vigiclient
grep -n '_servo_send_if_changed\|pilot_heartbeat\|pilot-lock\|LOOK_LIMIT' \
  /usr/local/vigiclient/local-ap/vigi-portal.py \
  /usr/local/vigiclient/local-ap/static/control.js | head -25
grep VIGI_LOCAL_DRIVE /etc/systemd/system/vigiclient.service.d/encode.conf /usr/local/vigiclient/rdk-pigpio.js | head -5
