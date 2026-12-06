#!/usr/bin/env bash
set +e
echo "==== manual UI log ===="
tail -50 /tmp/airbot_manual_ui.log
echo "==== arm port ===="
timeout 2 bash -c 'echo >/dev/tcp/192.168.25.201/50071' && echo ARM_PORT_OK || echo ARM_PORT_FAIL
echo "==== status ===="
curl -sS --max-time 4 http://127.0.0.1:8014/api/status || echo STATUS_FAIL
echo
echo "==== POST freedrive enable ===="
python3 - <<'PY'
import json, urllib.request, urllib.error
req = urllib.request.Request(
    "http://127.0.0.1:8014/api/freedrive",
    data=json.dumps({"enable": True}).encode(),
    headers={"Content-Type": "application/json"},
    method="POST",
)
try:
    with urllib.request.urlopen(req, timeout=25) as r:
        print(r.status, r.read().decode()[:1200])
except urllib.error.HTTPError as e:
    print("HTTP", e.code, e.read().decode()[:1200])
except Exception as e:
    print("ERR", type(e).__name__, e)
PY
echo "==== procs ===="
pgrep -af 'cup_stereo|airbot_manual|mouth_approach|ee_teleop' | grep -v pgrep | head -15
echo "==== ports ===="
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
