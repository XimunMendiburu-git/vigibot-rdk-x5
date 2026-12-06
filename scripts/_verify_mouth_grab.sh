#!/usr/bin/env bash
# Verify mouth-open → cup grab trigger path (simulates alert flag).
set -euo pipefail
export HOME=/home/sunrise

echo "=== PIDs ==="
pgrep -af 'cup_stereo_distance|mouth_open_alert|mouth_approach|ee_teleop' | grep -v bash || echo NONE

echo "=== Clear ESTOP + simulate mouth alert flag ==="
rm -f /tmp/airbot_estop.flag
# Ensure cup is idle / armed for rising edge
python3 - <<'PY'
import json, time, os
p = "/tmp/cup_seek_status.json"
phase = "?"
if os.path.isfile(p):
    try:
        phase = json.load(open(p)).get("phase")
    except Exception:
        pass
print("phase_before=", phase)
# Drop stale flag then pulse a new one (rising edge via flag watcher)
flag = "/tmp/mouth_open_alert.flag"
if os.path.isfile(flag):
    os.remove(flag)
time.sleep(0.4)
open(flag, "w").write(json.dumps({"src": "verify_mouth_grab", "ts": time.time()}))
print("flag_written")
PY

sleep 5
echo "=== After trigger ==="
cat /tmp/cup_seek_status.json 2>/dev/null || echo NO_STATUS
echo
echo "=== Log (grab path) ==="
grep -E 'YOLO seek|arm lease|AIRBOT ready|FOLLOW_ONLY|mode=GRAB|enter approach|enter grasp|grasp result|mouth_flag|mouth_open' /tmp/cup_stereo_distance.log | tail -40 || true
echo
echo "=== Overlay status ==="
curl -s --max-time 2 http://127.0.0.1:8011/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print({k:d.get(k) for k in ("alert","open","held_s","cup_phase","cup_message")})' || true
echo
echo "=== usb0 ==="
ip -br addr show usb0 || true
echo DONE
