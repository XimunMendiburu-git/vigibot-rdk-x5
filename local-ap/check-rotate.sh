#!/usr/bin/env bash
echo "=== procs ==="
pgrep -af '/usr/local/vigiclient/vigi-encode' | grep -v pgrep
echo "=== sys diffusion ==="
python3 - <<'PY'
import json
print(json.dumps(json.load(open("/usr/local/vigiclient/sys.json"))["CMDDIFFUSION"], indent=2))
PY
echo "=== log rot ==="
grep -iE 'rot=|rotate=' /var/log/vigiclient.log 2>/dev/null | tail -15
echo "=== journal ==="
journalctl -u vigiclient --since "2 min ago" --no-pager 2>/dev/null | grep -iE 'rot=|Diffusion|180' | tail -20
echo "=== boot video ==="
grep -n ROTATE /usr/local/vigiclient/vigi-boot-video.sh 2>/dev/null || echo no ROTATE in boot
cat /usr/local/vigiclient/vigi-boot-video.sh 2>/dev/null | head -40
