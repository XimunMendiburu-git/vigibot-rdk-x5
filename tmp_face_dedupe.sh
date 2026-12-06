#!/bin/bash
set +e
echo "==== dedupe $(date -Iseconds) ===="
# Keep one mono2d binary + one landmarks binary + watchdog
# Kill extras (keep newest of each binary)
dedupe_bin() {
  local pat="$1"
  local pids
  pids=$(pgrep -f "$pat" | sort -n || true)
  local n
  n=$(echo "$pids" | grep -c . || true)
  echo "pat=$pat count=$n pids=$pids"
  if [ "$n" -gt 1 ]; then
    local keep
    keep=$(echo "$pids" | tail -1)
    for p in $pids; do
      if [ "$p" != "$keep" ]; then
        echo " kill duplicate $p"
        kill -9 "$p" 2>/dev/null || true
      fi
    done
    echo " keep $keep"
  fi
}
# Kill wrapper ros2 run leftovers that have no child? Focus on actual binaries.
dedupe_bin '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection'
dedupe_bin '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection'
sleep 2
# If landmarks died, respawn once
if ! pgrep -f '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' >/dev/null; then
  echo "respawn landmarks"
  set +u; source /opt/ros/humble/setup.bash; source /opt/tros/humble/setup.bash; set -u
  export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
  export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  nohup ros2 run face_landmarks_detection face_landmarks_detection --ros-args --log-level warn \
    -p is_shared_mem_sub:=1 -p is_sync_mode:=1 -p dump_render_img:=0 \
    -p model_file_name:=/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm \
    -p ai_msg_pub_topic_name:=/hobot_face_landmarks_detection \
    -p ai_msg_sub_topic_name:=/hobot_mono2d_body_detection \
    >>/tmp/face_landmarks_gemini.log 2>&1 &
  sleep 3
fi
# Ensure watchdog exists for mono2d
if ! pgrep -f mono2d_watchdog >/dev/null; then
  echo "warn: no mono2d_watchdog"
fi
echo "=== after ==="
pgrep -af 'mono2d_body_detection|face_landmarks_detection|gemini_bridge|mono2d_watch' | grep -v pgrep
sleep 5
echo "=== mouth ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
tail -5 /tmp/mouth_open_alert.log
set +u; source /opt/ros/humble/setup.bash; source /opt/tros/humble/setup.bash; set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1
timeout 8 python3 - <<'PY'
import rclpy, time
from ai_msgs.msg import PerceptionTargets
rclpy.init(); n=rclpy.create_node('v')
c={"m":0,"f":0,"k":0}
def cb(msg):
    c["m"]+=1
    for t in msg.targets:
        for r in t.rois:
            if r.type=="face": c["f"]+=1
    if c["m"]>=4: raise SystemExit
n.create_subscription(PerceptionTargets,"/hobot_mono2d_body_detection",cb,10)
t0=time.time()
while time.time()-t0<6 and c["m"]<4:
    rclpy.spin_once(n, timeout_sec=0.3)
print("MONO", c)
n.destroy_node()
n=rclpy.create_node('v2')
c2={"m":0,"k":0}
def cb2(msg):
    c2["m"]+=1
    for t in msg.targets:
        for p in t.points:
            if len(p.point)>=100: c2["k"]+=1
    if c2["m"]>=4: raise SystemExit
n.create_subscription(PerceptionTargets,"/hobot_face_landmarks_detection",cb2,10)
t0=time.time()
while time.time()-t0<6 and c2["m"]<4:
    rclpy.spin_once(n, timeout_sec=0.3)
print("LM", c2)
n.destroy_node(); rclpy.shutdown()
PY
echo DONE