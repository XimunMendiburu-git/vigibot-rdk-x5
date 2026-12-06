#!/usr/bin/env bash
set -euo pipefail
echo "=== PIDs ==="
pgrep -af 'cup_stereo_distance.py' | grep -v bash || echo NO_CUP
echo -n "cup_count="
pgrep -c -f '/home/sunrise/cup_stereo_distance.py' || echo 0
echo "=== api ==="
curl -s --max-time 2 http://127.0.0.1:8012/api/control || echo NO_8012
echo
echo "=== status ==="
cat /tmp/cup_seek_status.json 2>/dev/null || echo NO_STATUS
echo
echo "=== airbot log ==="
grep -E 'AIRBOT|dry_run|FOLLOW|connect|armed|lease|ready|FORCE_LIVE' /tmp/cup_stereo_distance.log | tail -30 || true
echo "=== usb0 ==="
ip -4 addr show usb0 | grep inet || true
