#!/bin/bash
echo "=== cup log tail ==="
tail -50 /tmp/cup_stereo_distance.log
echo "=== status ==="
python3 - <<'PY'
import json
try:
    d = json.load(open("/tmp/cup_seek_status.json", encoding="utf-8"))
    keys = ("phase", "message", "cup_found", "airbot")
    print({k: d.get(k) for k in keys if k in d or True})
except Exception as exc:
    print("no status:", exc)
PY
echo "=== pycache clear hint ==="
rm -f /home/sunrise/airbot/__pycache__/cam_tcp*.pyc /home/sunrise/airbot/__pycache__/visual_servo*.pyc 2>/dev/null || true
echo DONE
