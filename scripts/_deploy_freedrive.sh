#!/usr/bin/env bash
# Install freedrive (gravity compensation) UI + driver, restart :8014, reinject overlay.
set -euo pipefail
AIR=/home/sunrise/vigibot-airbot
mkdir -p "$AIR/scripts/airbot"

cp -a /tmp/airbot_manual_ui.py "$AIR/scripts/airbot_manual_ui.py"
cp -a /tmp/airbot_manual_ui.py /home/sunrise/airbot_manual_ui.py
cp -a /tmp/driver.py "$AIR/scripts/airbot/driver.py"
cp -a /tmp/start_airbot_manual_ui.sh /home/sunrise/start_airbot_manual_ui.sh
cp -a /tmp/start_airbot_manual_ui.sh "$AIR/scripts/start_airbot_manual_ui.sh"
cp -a /tmp/inject_manual_control_overlay.sh /home/sunrise/inject_manual_control_overlay.sh
cp -a /tmp/inject_manual_control_overlay.sh "$AIR/scripts/inject_manual_control_overlay.sh"

for f in \
  "$AIR/scripts/airbot/driver.py" \
  "$AIR/scripts/airbot_manual_ui.py" \
  /home/sunrise/airbot_manual_ui.py \
  /home/sunrise/start_airbot_manual_ui.sh \
  "$AIR/scripts/start_airbot_manual_ui.sh" \
  /home/sunrise/inject_manual_control_overlay.sh \
  "$AIR/scripts/inject_manual_control_overlay.sh"
do
  [ -f "$f" ] || continue
  tr -d '\r' <"$f" >"${f}.lf" && mv "${f}.lf" "$f"
done
chmod +x /home/sunrise/start_airbot_manual_ui.sh "$AIR/scripts/start_airbot_manual_ui.sh"
chmod +x /home/sunrise/inject_manual_control_overlay.sh "$AIR/scripts/inject_manual_control_overlay.sh"

echo "==== restart manual UI :8014 ===="
bash /home/sunrise/start_airbot_manual_ui.sh
sleep 1.8

echo "==== reinject overlay into TogetheROS :8000 ===="
bash /home/sunrise/inject_manual_control_overlay.sh || sudo bash /home/sunrise/inject_manual_control_overlay.sh

echo "==== status ===="
UIPID="$(cat /tmp/airbot_manual_ui.pid 2>/dev/null || true)"
echo "ui_pid=$UIPID"
python3 - <<'PY'
import json, urllib.request
raw = urllib.request.urlopen("http://127.0.0.1:8014/api/status", timeout=4).read()
d = json.loads(raw)
s = d.get("status", d)
print("ok", d.get("ok"), "connected", s.get("connected"), "armed", s.get("armed"),
      "freedrive", s.get("freedrive"), "dry", s.get("dry_run"), "estop", s.get("estop"))
print("message", s.get("message") or s.get("last_ok"))
PY

echo "==== overlay markers ===="
curl -sS --max-time 3 http://127.0.0.1:8014/overlay.js | grep -c 'amu-fd\|FREEDRIVE\|Guide main' || true

echo "==== API freedrive enable/disable (live) ===="
python3 - <<'PY'
import json, urllib.request

def post(path, body):
    req = urllib.request.Request(
        "http://127.0.0.1:8014" + path,
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", "replace")
        try:
            j = json.loads(body)
        except Exception:
            j = {"raw": body}
        return e.code, j

code, j = post("/api/freedrive", {"enable": True})
s = j.get("status", j)
print("ENABLE", code, "ok", j.get("ok"), "freedrive", s.get("freedrive"),
      "msg", s.get("message") or j.get("error") or s.get("last_ok"))

code2, j2 = post("/api/freedrive", {"enable": False})
s2 = j2.get("status", j2)
print("DISABLE", code2, "ok", j2.get("ok"), "freedrive", s2.get("freedrive"),
      "msg", s2.get("message") or j2.get("error") or s2.get("last_ok"))

# cup seek must be refused while on
post("/api/freedrive", {"enable": True})
code3, j3 = post("/api/cup", {"action": "start"})
print("CUP_WHILE_FD", code3, "ok", j3.get("ok"), "err", j3.get("error"))
post("/api/freedrive", {"enable": False})
PY

echo "==== ports ===="
ss -ltn | grep -E '8000|8014' || true
echo "==== deploy freedrive done ===="
