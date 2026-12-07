#!/bin/bash
set +e
echo "=== verify push 1.00 ==="
pgrep -af 'cup_stereo_distance|mouth_open_alert' || echo DEAD
PID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
echo "pid=$PID"
if [ -n "$PID" ] && [ -d /proc/$PID ]; then
  tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_PUSH|AIRBOT_GRASP_RETREAT|AIRBOT_GRASP_PUSH_MAX|AIRBOT_HOME_MAX|AIRBOT_SERVO_MAX|AIRBOT_CART_MAX|AIRBOT_GRASP_CHUNK|AIRBOT_GRASP_SETTLE' | sort
fi
echo "--- log ---"
grep -E 'cup_stereo_distance ready|YOLO loaded|YOLO ready|AIRBOT ready|push=|max_vel|Traceback|ERROR|armed' /tmp/cup_stereo_distance.log | tail -30
echo "--- adaptive proof ---"
python3 - <<'PY'
push=1.00; z=0.25; mx=1.25
for r in (0.25,0.30,0.35,0.50):
  p=min(mx,max(0.08,push+(r-z)))
  print(f"range={r:.2f} adaptive={p:.3f} clamped={p>=mx-1e-9}")
print("base_headroom_m", round(mx-push, 3))
assert push < mx - 0.05
print("NO_CLAMP_AT_BASE OK")
PY
echo "=== ok ==="
