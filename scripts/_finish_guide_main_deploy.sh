#!/usr/bin/env bash
# Finish Guide-main deploy: install from /tmp, restart UI, verify freedrive kills cup.
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) finish_guide_main_deploy BEGIN ===="

install_lf() {
  local src="$1" dst="$2"
  [ -f "$src" ] || { echo "MISSING $src"; return 1; }
  mkdir -p "$(dirname "$dst")"
  tr -d '\r' <"$src" >"${dst}.lf"
  mv "${dst}.lf" "$dst"
  echo "installed $dst"
}

# --- 1) install files uploaded to /tmp ---
install_lf /tmp/airbot_manual_ui.py /home/sunrise/airbot_manual_ui.py
install_lf /tmp/airbot_manual_ui.py "$AIR/scripts/airbot_manual_ui.py"
if [ -f /tmp/start_cup_seek.sh ]; then
  install_lf /tmp/start_cup_seek.sh /home/sunrise/start_cup_seek.sh
  install_lf /tmp/start_cup_seek.sh "$AIR/scripts/start_cup_seek.sh"
  chmod +x /home/sunrise/start_cup_seek.sh "$AIR/scripts/start_cup_seek.sh"
fi
if [ -f /tmp/start_airbot_manual_ui.sh ]; then
  install_lf /tmp/start_airbot_manual_ui.sh /home/sunrise/start_airbot_manual_ui.sh
  install_lf /tmp/start_airbot_manual_ui.sh "$AIR/scripts/start_airbot_manual_ui.sh"
  chmod +x /home/sunrise/start_airbot_manual_ui.sh "$AIR/scripts/start_airbot_manual_ui.sh"
fi
if [ -f /tmp/driver.py ]; then
  install_lf /tmp/driver.py "$AIR/scripts/airbot/driver.py"
  mkdir -p /home/sunrise/airbot
  install_lf /tmp/driver.py /home/sunrise/airbot/driver.py
fi

# --- 2) clear stuck flags; leave any prior gravity-comp / cup ---
rm -f /tmp/airbot_estop.flag /tmp/airbot_manual_ui.active /tmp/cup_seek_active.flag
# Brief UI up only to leave gravity compensation if arm stuck in freedrive
pkill -f 'airbot_manual_ui.py' 2>/dev/null || true
fuser -k 8014/tcp 2>/dev/null || true
sleep 0.8
bash /home/sunrise/start_airbot_manual_ui.sh || true
sleep 2.0
python3 - <<'PY' || true
import json, urllib.request, urllib.error
def post(path, body):
    req = urllib.request.Request(
        "http://127.0.0.1:8014" + path,
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            print(path, r.status, r.read()[:200])
    except Exception as e:
        print(path, "err", e)
post("/api/freedrive", {"enable": False})
post("/api/clear_estop", {})
PY
# Ensure cup is running so freedrive-ON test must kill it
if ! pgrep -f 'cup_stereo_distance.py' >/dev/null 2>&1; then
  echo "==== start cup seek (precondition) ===="
  bash /home/sunrise/start_cup_seek.sh || true
  sleep 3
else
  echo "cup already running"
  sleep 1
fi
echo "cup_before=$(pgrep -n -f '/home/sunrise/cup_stereo_distance.py' || pgrep -n -f 'cup_stereo_distance.py' || true)"

# --- 3) restart manual UI LIVE (unique client name) ---
echo "==== restart manual UI :8014 ===="
bash /home/sunrise/start_airbot_manual_ui.sh
sleep 2.5
for i in 1 2 3 4 5 6 7 8; do
  if curl -sS --max-time 2 "http://127.0.0.1:8014/api/status" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

# reinject overlay (best-effort)
if [ -x /home/sunrise/inject_manual_control_overlay.sh ]; then
  echo sunrise | sudo -S bash /home/sunrise/inject_manual_control_overlay.sh || \
    bash /home/sunrise/inject_manual_control_overlay.sh || true
fi

# --- 4) API tests ---
echo "==== API freedrive / cup tests ===="
python3 - <<'PY'
import json, subprocess, time, urllib.request, urllib.error, sys

BASE = "http://127.0.0.1:8014"

def get_status():
    raw = urllib.request.urlopen(BASE + "/api/status", timeout=6).read()
    d = json.loads(raw)
    return d.get("status", d)

def post(path, body, timeout=30):
    req = urllib.request.Request(
        BASE + path,
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", "replace")
        try:
            j = json.loads(raw)
        except Exception:
            j = {"raw": raw}
        return e.code, j

def alive(needle):
    try:
        out = subprocess.check_output(["pgrep", "-af", needle], text=True)
        return any(needle in ln and "pgrep" not in ln for ln in out.splitlines())
    except Exception:
        return False

s = get_status()
print(
    "STATUS connected=%s dry=%s armed=%s fd=%s estop=%s msg=%s"
    % (
        s.get("connected"),
        s.get("dry_run"),
        s.get("armed"),
        s.get("freedrive"),
        s.get("estop"),
        s.get("message") or s.get("last_ok"),
    )
)
if s.get("dry_run"):
    print("WARN: UI still dry_run — arm gRPC may be stuck; will still try freedrive")

print("cup_before", alive("cup_stereo_distance.py"), "ui_before", alive("airbot_manual_ui.py"))

# Give cup a moment to hold lease, then Guide main must steal it.
time.sleep(1.0)
code, j = post("/api/freedrive", {"enable": True}, timeout=40)
s = j.get("status", j)
msg = s.get("last_ok") or s.get("message") or j.get("error") or ""
print(
    "FD_ON",
    code,
    "ok",
    j.get("ok"),
    "fd",
    s.get("freedrive"),
    "cup",
    alive("cup_stereo_distance.py"),
    "ui",
    alive("airbot_manual_ui.py"),
    "msg",
    msg,
)
if not (j.get("ok") and s.get("freedrive")):
    print("retry freedrive after lease settle...")
    time.sleep(3.0)
    code, j = post("/api/freedrive", {"enable": True}, timeout=40)
    s = j.get("status", j)
    msg = s.get("last_ok") or s.get("message") or j.get("error") or ""
    print(
        "FD_ON_RETRY",
        code,
        "ok",
        j.get("ok"),
        "fd",
        s.get("freedrive"),
        "cup",
        alive("cup_stereo_distance.py"),
        "msg",
        msg,
    )
if not (j.get("ok") and s.get("freedrive") and not alive("cup_stereo_distance.py")):
    print("FAIL: freedrive enable must kill cup and set freedrive ON; err=", j.get("error"), s.get("last_error"))
    sys.exit(2)
if "cup seek arrêté" not in str(msg):
    print("WARN: expected FR status containing cup seek arrêté, got:", msg)

code, j = post("/api/freedrive", {"enable": False})
s = j.get("status", j)
print(
    "FD_OFF",
    code,
    "ok",
    j.get("ok"),
    "fd",
    s.get("freedrive"),
    "cup_still",
    alive("cup_stereo_distance.py"),
    "msg",
    s.get("last_ok") or s.get("message"),
)
if alive("cup_stereo_distance.py"):
    print("FAIL: Guide main OFF must NOT auto-restart cup")
    sys.exit(3)

code, j = post("/api/arm", {"armed": True})
print("ARM", code, "ok", j.get("ok"), "armed", (j.get("status") or {}).get("armed"))

code, j = post("/api/cup", {"action": "start"})
print(
    "CUP_START",
    code,
    "ok",
    j.get("ok"),
    "err",
    j.get("error"),
    "cup",
    alive("cup_stereo_distance.py"),
    "ui",
    alive("airbot_manual_ui.py"),
)
if not (j.get("ok") and alive("cup_stereo_distance.py") and alive("airbot_manual_ui.py")):
    print("FAIL: cup start must succeed and keep UI alive")
    sys.exit(4)

# leave cup running so :8012 is up (stack video); UI must stay alive
time.sleep(2.0)
s = get_status()
print(
    "FINAL connected=%s dry=%s armed=%s fd=%s cup=%s ui=%s last_ok=%s"
    % (
        s.get("connected"),
        s.get("dry_run"),
        s.get("armed"),
        s.get("freedrive"),
        alive("cup_stereo_distance.py"),
        alive("airbot_manual_ui.py"),
        s.get("last_ok"),
    )
)
if not alive("cup_stereo_distance.py"):
    print("FAIL: cup should remain running for :8012")
    sys.exit(5)
if not alive("airbot_manual_ui.py"):
    print("FAIL: manual UI died")
    sys.exit(6)
print("API_TESTS_OK")
PY

# --- 5) ports / stack ---
echo "==== ports ===="
for p in 8000 8011 8012 8014; do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:${p}/" || echo FAIL)
  echo "port_${p}=${code}"
done

# If 8012 still down, wait a bit for cup MJPEG
if ! curl -sS -o /dev/null --max-time 2 "http://127.0.0.1:8012/" 2>/dev/null; then
  echo "waiting for cup :8012 ..."
  sleep 3
  curl -sS -o /dev/null -w 'port_8012_retry=%{http_code}\n' --max-time 3 "http://127.0.0.1:8012/" || echo "port_8012_retry=FAIL"
fi

# Face :8000 — if down, note only (nuclear recover is heavier)
if ! curl -sS -o /dev/null --max-time 2 "http://127.0.0.1:8000/" 2>/dev/null; then
  echo "WARN: :8000 down — Face stack may need recover"
fi

echo "==== procs ===="
pgrep -af 'cup_stereo_distance|airbot_manual_ui|mouth_open_alert|gemini_bridge|orbbec_camera|component_container' \
  | grep -v 'pgrep -af\|finish_guide' | head -20 || true

echo "==== $(date -Iseconds) finish_guide_main_deploy DONE ===="
