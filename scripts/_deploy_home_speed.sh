#!/usr/bin/env bash
# Install slow-home limits + restart manual UI only (leave cup seek alone).
set -euo pipefail
AIR=/home/sunrise/vigibot-airbot
mkdir -p "$AIR/scripts/airbot"
cp -a /tmp/airbot_manual_ui.py "$AIR/scripts/airbot_manual_ui.py"
cp -a /tmp/airbot_manual_ui.py /home/sunrise/airbot_manual_ui.py
cp -a /tmp/start_airbot_manual_ui.sh /home/sunrise/start_airbot_manual_ui.sh
cp -a /tmp/start_airbot_manual_ui.sh "$AIR/scripts/start_airbot_manual_ui.sh"

for f in \
  "$AIR/scripts/airbot/driver.py" \
  "$AIR/scripts/airbot_manual_ui.py" \
  /home/sunrise/airbot_manual_ui.py \
  /home/sunrise/start_airbot_manual_ui.sh \
  "$AIR/scripts/start_airbot_manual_ui.sh"
do
  [ -f "$f" ] || continue
  tr -d '\r' <"$f" >"${f}.lf" && mv "${f}.lf" "$f"
done
chmod +x /home/sunrise/start_airbot_manual_ui.sh "$AIR/scripts/start_airbot_manual_ui.sh"

echo "==== cup seek before UI restart (must survive) ===="
pgrep -af cup_stereo_distance.py || echo "cup_seek not running"
CUP_PID="$(pgrep -f cup_stereo_distance.py | head -1 || true)"

echo "==== restart manual UI only ===="
bash /home/sunrise/start_airbot_manual_ui.sh
sleep 1.5

echo "==== verify home env in UI process ===="
UIPID="$(cat /tmp/airbot_manual_ui.pid 2>/dev/null || true)"
echo "ui_pid=$UIPID"
if [ -n "${UIPID:-}" ] && [ -d "/proc/$UIPID" ]; then
  tr '\0' '\n' < /proc/"$UIPID"/environ | grep -E 'AIRBOT_HOME_|AIRBOT_UI_PORT' | sort
fi

echo "==== status JSON home limits ===="
python3 - <<'PY'
import json, urllib.request
raw = urllib.request.urlopen("http://127.0.0.1:8014/api/status", timeout=3).read()
d = json.loads(raw)
lim = d.get("limits") or {}
print("last_ok", d.get("last_ok"))
for k in ("max_vel", "home_max_vel", "home_accel", "home_vel_scale"):
    print(k, lim.get(k))
PY

echo "==== cup seek after ===="
pgrep -af cup_stereo_distance.py || echo "cup_seek not running"
if [ -n "${CUP_PID:-}" ]; then
  if kill -0 "$CUP_PID" 2>/dev/null; then
    echo "cup_seek pid $CUP_PID still alive OK"
  else
    echo "WARN cup_seek pid gone"
  fi
fi

echo "==== code path markers ===="
grep -n "AIRBOT_HOME_MAX_VEL\|named_pose_speed_limits\|named_pose\[" "$AIR/scripts/airbot/driver.py" | head -20
grep -n "AIRBOT_HOME_MAX_VEL\|home_max_vel\|pose .*limits" "$AIR/scripts/airbot_manual_ui.py" | head -15
grep -n "AIRBOT_HOME_" /home/sunrise/start_airbot_manual_ui.sh
echo "==== deploy home speed done ===="
