#!/usr/bin/env bash
set -eu
echo "=== service ==="
systemctl is-active vigiclient
systemctl show vigiclient -p NRestarts -p ActiveEnterTimestamp -p MainPID
echo "=== log tail ==="
tail -30 /var/log/vigiclient.log
echo "=== socket to vigibot ==="
ss -tnp | grep 94.23 || echo NONE
echo "=== encode ==="
ps aux | grep -E 'vigi-encode-x264|vigi-boot' | grep -v grep || echo NO_ENC
echo "=== identity ==="
python3 - <<'PY'
import json
from pathlib import Path
d=json.loads(Path("/etc/vigibot/robot.json").read_text())
print("NAME=",d.get("NAME"))
print("PASSWORD=",d.get("PASSWORD"))
PY
echo "=== last disconnects ==="
grep -E "Connected|Disconnected|Receiving|Client start|error|Error" /var/log/vigiclient.log | tail -40
