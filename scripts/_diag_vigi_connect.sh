#!/usr/bin/env bash
set -eu
echo "=== identity ==="
python3 - <<'PY'
import json
from pathlib import Path
for p in ["/etc/vigibot/robot.json","/usr/local/vigiclient/robot.json"]:
    path=Path(p)
    print(p, "exists" if path.exists() else "MISSING")
    if path.exists():
        d=json.loads(path.read_text())
        print(" NAME=", repr(d.get("NAME")))
        print(" PASS=", repr(d.get("PASSWORD")))
        print(" keys=", sorted(d.keys()))
PY
echo "=== recent log ==="
tail -100 /var/log/vigiclient.log 2>/dev/null || true
echo "=== follow 15s ==="
systemctl restart vigiclient
sleep 12
tail -50 /var/log/vigiclient.log
echo "=== sockets ==="
ss -tnp | grep -E 'node|94.23|8042|443' || true
echo "=== boot video ==="
ps aux | grep -E 'vigi-encode|vigi-boot|clientrobot' | grep -v grep
ls -la /run/vigi-camera.env 2>/dev/null || true
cat /run/vigi-camera.env 2>/dev/null || true
