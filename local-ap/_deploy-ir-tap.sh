#!/usr/bin/env bash
set -euo pipefail
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py
cp /tmp/control.js /usr/local/vigiclient/local-ap/static/control.js
cp /tmp/control.html /usr/local/vigiclient/local-ap/static/control.html
# Keep vigiclient up; only reload portal (avoids killing gpio sock).
systemctl restart vigi-portal
sleep 2
systemctl is-active vigi-portal
ls -l /run/vigi-gpio.sock || echo NO_SOCK
python3 - <<'PY'
import json, urllib.request
# toggle IR on then off
for on in (True, False):
  body=json.dumps({"drive":0,"turn":0,"buzzer":False,"ir_left":on,"pan":0,"tilt":0,"claw":0,"grip":0}).encode()
  req=urllib.request.Request("http://127.0.0.1/api/drive", data=body, headers={"Content-Type":"application/json"})
  print(urllib.request.urlopen(req, timeout=3).read().decode())
print("ir bcm13 value:")
import pathlib
p=pathlib.Path("/sys/class/gpio/gpio357/value")
print(p.read_text().strip() if p.exists() else "gpio357 not exported yet")
PY
grep -n 'IR_LEFT\|_feed_ffmpeg\|_ffmpeg_writer\|ir_left' /usr/local/vigiclient/local-ap/vigi-portal.py | head -20
grep -n 'irLeft\|ir_left\|setIrLeft' /usr/local/vigiclient/local-ap/static/control.js | head -15
