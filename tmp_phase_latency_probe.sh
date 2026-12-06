#!/bin/bash
set +e
echo "=== airbot paths ==="
ls -la /home/sunrise/airbot /home/sunrise/vigibot-airbot/scripts/airbot 2>/dev/null | head -20
python3 - <<'PY'
import re, os, sys
sys.path.insert(0, "/home/sunrise")
sys.path.insert(0, "/home/sunrise/vigibot-airbot/scripts")
import airbot.visual_servo as vs
print("visual_servo", vs.__file__)
src = open(vs.__file__, encoding="utf-8").read()
for name, default in [("GRASP_CONFIRM_N","4"),("CENTER_CONFIRM_N","3")]:
    m = re.search(rf'AIRBOT_{name}".*?(\d+)', src)
    print(name, "code_default~", m.group(1) if m else "?", "env=", os.environ.get(f"AIRBOT_{name}"))
PY
PID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
echo "pidfile=$PID"
if [ -n "$PID" ] && [ -d "/proc/$PID" ]; then
  echo "=== environ AIRBOT/PYTHON ==="
  tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_|PYTHONPATH|CUP_' | sort
  echo "=== cmdline ==="
  tr '\0' ' ' < /proc/$PID/cmdline; echo
  echo "cwd=$(readlink /proc/$PID/cwd)"
fi
echo "=== start_cup settle/home/timeout ==="
grep -nE 'SETTLE|STEP_PAUSE|HOME_|APPROACH_TIMEOUT|GRASP_CONFIRM|CENTER_CONFIRM|PYTHONPATH' /home/sunrise/start_cup_seek.sh | head -40
