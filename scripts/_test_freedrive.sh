#!/usr/bin/env bash
set -uo pipefail
pkill -f cup_stereo_distance.py 2>/dev/null || true
rm -f /tmp/cup_seek_active.flag /tmp/cup_stereo_distance.pid 2>/dev/null || true
sleep 1
pgrep -af cup_stereo_distance.py || echo "cup_stopped"

python3 - <<'PY'
import json, urllib.request, urllib.error, time

def post(path, body):
    req = urllib.request.Request(
        "http://127.0.0.1:8014" + path,
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", "replace")
        try:
            j = json.loads(raw)
        except Exception:
            j = {"raw": raw}
        return e.code, j

def show(tag, code, j):
    s = j.get("status", j)
    print(
        tag,
        "HTTP", code,
        "ok=", j.get("ok"),
        "freedrive=", s.get("freedrive"),
        "armed=", s.get("armed"),
        "error=", j.get("error") or s.get("last_error"),
        "msg=", s.get("message") or s.get("last_ok"),
    )

code, j = post("/api/freedrive", {"enable": True})
show("ENABLE", code, j)
time.sleep(0.8)
code, j = post("/api/cup", {"action": "start"})
show("CUP_WHILE_ON", code, j)
code, j = post("/api/estop", {})
show("ESTOP", code, j)
assert not (j.get("status") or {}).get("freedrive"), "ESTOP must clear freedrive"
code, j = post("/api/clear_estop", {})
show("CLEAR", code, j)
code, j = post("/api/freedrive", {"enable": True})
show("ENABLE2", code, j)
code, j = post("/api/freedrive", {"enable": False})
show("DISABLE", code, j)
with urllib.request.urlopen("http://127.0.0.1:8014/api/status", timeout=4) as r:
    s = json.loads(r.read()).get("status", {})
print("FINAL freedrive=", s.get("freedrive"), "armed=", s.get("armed"), "msg=", s.get("message"))
PY

echo "==== log ===="
tail -n 35 /tmp/airbot_manual_ui.log
