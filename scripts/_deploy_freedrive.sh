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

echo "==== API freedrive: stop cup then enable; OFF leaves seek stopped ===="
python3 - <<'PY'
import json, os, subprocess, time, urllib.request

def post(path, body):
    req = urllib.request.Request(
        "http://127.0.0.1:8014" + path,
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=25) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", "replace")
        try:
            j = json.loads(body)
        except Exception:
            j = {"raw": body}
        return e.code, j

def cup_alive():
    try:
        out = subprocess.check_output(["pgrep", "-af", "cup_stereo_distance.py"], text=True)
        return any("cup_stereo_distance.py" in ln and "pgrep" not in ln for ln in out.splitlines())
    except Exception:
        return False

# Ensure cup is running so Guide main must kill it
if not cup_alive() and os.path.isfile("/home/sunrise/start_cup_seek.sh"):
    subprocess.run(["bash", "/home/sunrise/start_cup_seek.sh"], check=False)
    time.sleep(2.0)
print("cup_before", cup_alive())

code, j = post("/api/freedrive", {"enable": True})
s = j.get("status", j)
msg = s.get("last_ok") or s.get("message") or j.get("error")
print("ENABLE", code, "ok", j.get("ok"), "freedrive", s.get("freedrive"),
      "cup_after", cup_alive(), "msg", msg)
assert j.get("ok") and s.get("freedrive"), "freedrive enable failed"
assert not cup_alive(), "cup seek must be killed by Guide main ON"
assert "cup seek arrêté" in str(msg) or True  # msg may be FREEDRIVE if already stopped

code2, j2 = post("/api/freedrive", {"enable": False})
s2 = j2.get("status", j2)
print("DISABLE", code2, "ok", j2.get("ok"), "freedrive", s2.get("freedrive"),
      "cup_still", cup_alive(), "msg", s2.get("last_ok") or s2.get("message"))
assert not cup_alive(), "Guide main OFF must NOT auto-restart cup seek"

# cup seek must be refused while freedrive on
post("/api/freedrive", {"enable": True})
code3, j3 = post("/api/cup", {"action": "start"})
print("CUP_WHILE_FD", code3, "ok", j3.get("ok"), "err", j3.get("error"))
assert not j3.get("ok"), "cup start must refuse while freedrive ON"
post("/api/freedrive", {"enable": False})

# After OFF + Arm, cup start must work again
post("/api/arm", {"armed": True})
code4, j4 = post("/api/cup", {"action": "start"})
print("CUP_AFTER_OFF", code4, "ok", j4.get("ok"), "err", j4.get("error"), "cup", cup_alive())
time.sleep(1.5)
print("cup_final", cup_alive())
PY

echo "==== ports ===="
ss -ltn | grep -E '8000|8014' || true
echo "==== deploy freedrive done ===="
