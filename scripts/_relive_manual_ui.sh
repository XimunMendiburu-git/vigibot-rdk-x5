#!/usr/bin/env bash
# Restart manual UI with a fresh client name so gRPC registration clears.
set -euo pipefail
pkill -f 'airbot_manual_ui.py' 2>/dev/null || true
fuser -k 8014/tcp 2>/dev/null || true
sleep 1.2
# Unique client name avoids "already registered" after fast restart.
export AIRBOT_UI_CLIENT="rdk-x5-manual-ui-$$"
export AIRBOT_DRY_RUN=0
export AIRBOT_FORCE_LIVE=1
export AIRBOT_HOME_MAX_VEL="${AIRBOT_HOME_MAX_VEL:-0.05}"
export AIRBOT_HOME_ACCEL="${AIRBOT_HOME_ACCEL:-0.08}"
export AIRBOT_HOME_VEL_SCALE="${AIRBOT_HOME_VEL_SCALE:-0.12}"
bash /home/sunrise/start_airbot_manual_ui.sh
sleep 2
python3 - <<'PY'
import json, urllib.request
raw = urllib.request.urlopen("http://127.0.0.1:8014/api/status", timeout=4).read()
d = json.loads(raw)
s = d.get("status", d)
print("dry_run", s.get("dry_run"))
print("last_error", s.get("last_error"))
print("last_ok", s.get("last_ok"))
print("home_max_vel", (s.get("limits") or {}).get("home_max_vel"))
print("home_accel", (s.get("limits") or {}).get("home_accel"))
print("home_vel_scale", (s.get("limits") or {}).get("home_vel_scale"))
print("cup", (s.get("procs") or {}).get("cup"))
PY
echo "==== cup seek ===="
pgrep -af cup_stereo_distance.py || echo "cup_seek not running"
UIPID=$(cat /tmp/airbot_manual_ui.pid)
echo "ui_pid=$UIPID client=$(tr '\0' '\n' </proc/$UIPID/environ | grep AIRBOT_UI_CLIENT)"
tr '\0' '\n' </proc/$UIPID/environ | grep AIRBOT_HOME_ | sort
