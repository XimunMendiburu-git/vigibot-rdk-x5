#!/bin/bash
set -euo pipefail
ROOT=/home/sunrise/vigibot-airbot
cd "$ROOT"
find "$ROOT" -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true
sed -i 's/\r$//' scripts/*.sh scripts/*.py scripts/airbot/*.py 2>/dev/null || true

SITE="$(python3 -c 'import site; print(site.getusersitepackages())')"
mkdir -p "$SITE"
echo "$ROOT/third_party" >"$SITE/vigibot_arm_p7_sdk.pth"
echo "/home/sunrise" >"$SITE/vigibot_airbot_pkg.pth"
echo "$ROOT/third_party" >>"$SITE/vigibot_airbot_pkg.pth"
echo "[pth] $SITE"

cp -f scripts/cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
cp -f scripts/mouth_open_alert.py /home/sunrise/mouth_open_alert.py
mkdir -p /home/sunrise/airbot
cp -a scripts/airbot/. /home/sunrise/airbot/
sed -i 's/\r$//' /home/sunrise/cup_stereo_distance.py /home/sunrise/mouth_open_alert.py /home/sunrise/airbot/*.py || true

# Optional live SDK import (needs grpcio on board).
python3 - <<'PY' || true
try:
    import arm_p7_sdk
    print("arm_p7_sdk OK", getattr(arm_p7_sdk,"__version__","?"), arm_p7_sdk.__file__)
except Exception as e:
    print("arm_p7_sdk import skipped/failed:", e)
    print("(DRY_RUN does not need it; install grpcio when the board has network)")
PY

export AIRBOT_DRY_RUN=1
export PYTHONPATH="/home/sunrise:$ROOT/scripts:$ROOT/third_party"
python3 /home/sunrise/vigibot-airbot/scripts/test_airbot_readonly.py
AIRBOT_ALLOW_MOTION=1 python3 /home/sunrise/vigibot-airbot/scripts/test_airbot_arm_pose.py

pkill -f 'ee_teleop_bridge' 2>/dev/null || true
fuser -k 8015/tcp 2>/dev/null || true
sleep 0.5
AIRBOT_DRY_RUN=1 PYTHONPATH="/home/sunrise:$ROOT/third_party" \
  nohup python3 /home/sunrise/airbot/ee_teleop_bridge.py >/tmp/airbot_teleop.log 2>&1 &
sleep 2
echo "=== teleop status ==="
curl -s http://127.0.0.1:8015/status || { echo FAIL; tail -30 /tmp/airbot_teleop.log; exit 1; }
echo
echo "=== auto_mode ==="
curl -s -X POST http://127.0.0.1:8015/api/auto_mode -H 'Content-Type: application/json' -d '{"enable":true}'
echo
ls -la /tmp/mouth_open_alert.flag /tmp/airbot_auto_mode.flag
echo DONE
