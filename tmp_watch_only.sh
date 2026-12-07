#!/usr/bin/env bash
set +e
PID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
echo PID=$PID
# If idle, re-trigger
ph0=$(python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")).get("phase"))' 2>/dev/null)
echo phase0=$ph0
if [[ "$ph0" == "idle" || "$ph0" == "center" ]]; then
  # if stuck center with null dist for long, restart cycle via flag after idle
  :
fi
# If currently idle or timed out, trigger; if active center keep watching
if [[ "$ph0" == "idle" ]]; then
  printf 'ts=%s\nreason=watch\n' "$(date +%s)" > /tmp/mouth_open_alert.flag
  source /opt/ros/humble/setup.bash >/dev/null 2>&1
  source /opt/tros/humble/setup.bash >/dev/null 2>&1
  timeout 3 ros2 topic pub --once /mouth_open_alert std_msgs/msg/Bool "{data: true}" 2>/dev/null || true
fi

for i in $(seq 1 45); do
  python3 - <<'PY'
import json, time
d=json.load(open("/tmp/cup_seek_status.json"))
print(f"{d.get('phase')}|Z={d.get('distance_m')}|y={d.get('y_m')}|score={d.get('cup_score')}|{str(d.get('message'))[:70]}")
PY
  kill -0 "$PID" 2>/dev/null || { echo DEAD; break; }
  ph=$(python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")).get("phase"))')
  if [[ "$ph" == "grasp" ]]; then
    echo REAL_GRASP
    break
  fi
  sleep 1
done

echo "=== KEY ==="
grep -E 'CENTER_GOOD|CENTER_READY|GRASP_ALLOWED|GRASP_BLOCKED|enter GRASP|center_timeout|re-APPROACH|YOLO_FLUX_KILLED|CENTRAGE image Z=|first_infer ok|face_pause done' /tmp/cup_stereo_distance.log | tail -40
curl -s -o /dev/null -w '8012=%{http_code}\n' --max-time 2 http://127.0.0.1:8012/
kill -0 "$PID" 2>/dev/null && echo ALIVE || echo DEAD
cat /tmp/cup_seek_status.json; echo
echo WATCH_DONE
