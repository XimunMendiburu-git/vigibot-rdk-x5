#!/usr/bin/env bash
set -uo pipefail
echo "=== HTTP checks ==="
for u in \
  "http://127.0.0.1:8000/TogetheROS/" \
  "http://127.0.0.1:8014/" \
  "http://127.0.0.1:8014/overlay.js" \
  "http://127.0.0.1:8014/api/status" \
  "http://127.0.0.1:8011/status"
do
  code=$(curl -sS -o /dev/null -w "%{http_code}" --max-time 3 "$u" || echo FAIL)
  echo "$code  $u"
done

echo "=== inject markers ==="
grep -n "overlay-inject\|manual-ui-inject" \
  /opt/tros/humble/lib/websocket/webservice/html/TogetheROS/index.html | head -20

echo "=== usb0 ==="
ip -4 addr show usb0 | sed -n "1,3p"

echo "=== stop cup for jog lease ==="
pkill -f cup_stereo_distance.py 2>/dev/null || true
sleep 1
rm -f /tmp/cup_seek_active.flag /tmp/airbot_estop.flag

python3 - <<'PY'
import json, urllib.request

def post(path, body):
    req = urllib.request.Request(
        "http://127.0.0.1:8014" + path,
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)

def get():
    with urllib.request.urlopen("http://127.0.0.1:8014/api/status", timeout=5) as r:
        return json.load(r)

st = get()["status"]
print("before", "tcp_mm=", st.get("tcp_mm"), "dry=", st.get("dry_run"), "armed=", st.get("armed"))
print("clear", post("/api/clear_estop", {}).get("ok"))
arm = post("/api/arm", {"armed": True})
print("arm_ok", arm.get("ok"), "err", arm.get("error"), "armed", (arm.get("status") or {}).get("armed"))
jog = post("/api/jog", {"axis": "z", "sign": 1, "step_mm": 5})
print("jog_up", jog.get("ok"), "err", jog.get("error"), "tcp", (jog.get("status") or {}).get("tcp_mm"), "last", (jog.get("status") or {}).get("last_ok"))
import time; time.sleep(1.0)
jog2 = post("/api/jog", {"axis": "z", "sign": -1, "step_mm": 5})
print("jog_dn", jog2.get("ok"), "err", jog2.get("error"), "tcp", (jog2.get("status") or {}).get("tcp_mm"), "last", (jog2.get("status") or {}).get("last_ok"))
dis = post("/api/arm", {"armed": False})
print("disarm", dis.get("ok"), "armed", (dis.get("status") or {}).get("armed"))
PY

echo "=== restart cup ==="
bash /home/sunrise/start_cup_seek.sh || true
sleep 1
echo "=== ports/procs ==="
ss -ltn | grep -E ":8000|:8011|:8012|:8014" || true
pgrep -af "airbot_manual_ui|cup_stereo_distance|mouth_open_alert" | grep -v bash | head -10 || true
echo "DONE"
