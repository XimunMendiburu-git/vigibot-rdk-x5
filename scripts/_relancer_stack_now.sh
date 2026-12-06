#!/usr/bin/env bash
# Ordered mouth→cup→UI relaunch. Prefer yield before UI kill.
set +e
export HOME=/home/sunrise
LOG=/tmp/relancer_stack_now.log
exec >"$LOG" 2>&1
echo "==== $(date -Iseconds) relancer_stack_now BEGIN ===="

echo "=== [0] yield arm lease on :8014 ==="
curl -sS --max-time 3 -X POST -H 'Content-Type: application/json' -d '{}' \
  http://127.0.0.1:8014/api/yield -w '\nyield_http=%{http_code}\n' || echo yield_fail
sleep 1

kill_pidfile() {
  local f="$1"
  if [ -f "$f" ]; then
    local p
    p="$(cat "$f" 2>/dev/null)"
    [ -n "$p" ] && kill -9 "$p" 2>/dev/null || true
    rm -f "$f"
  fi
}
hard_kill_pat() {
  local pat="$1"
  pgrep -af "$pat" 2>/dev/null | while read -r line; do
    local p="${line%% *}"
    [ -z "$p" ] && continue
    case "$line" in
      *relancer_stack_now*) continue ;;
      *ui_restart_pipeline*) continue ;;
    esac
    echo "  kill -9 $p  ($pat)"
    kill -9 "$p" 2>/dev/null || true
  done
}

echo "=== [1] stop face / mouth / cup (keep Orbbec if up) ==="
kill_pidfile /tmp/cup_stereo_distance.pid
kill_pidfile /tmp/mouth_open_alert.pid
kill_pidfile /tmp/gemini_bridge_960.pid
kill_pidfile /tmp/face_gemini_pipeline.pid
kill_pidfile /tmp/hobot_codec_decode.pid
kill_pidfile /tmp/mono2d_watchdog.pid
kill_pidfile /tmp/mono2d_body.pid
kill_pidfile /tmp/face_landmarks_det.pid
kill_pidfile /tmp/face_landmarks_launch.pid

for pat in \
  'gemini_bridge_960.py' \
  'face_gemini_pipeline.py' \
  'cup_stereo_distance.py' \
  '/home/sunrise/mouth_open_alert.py' \
  '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' \
  '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' \
  'hobot_codec_republish' \
  '/opt/tros/humble/lib/websocket/websocket' \
  'ros2 launch websocket' \
  'ros2 launch hobot_codec' \
  'ros2 run face_landmarks_detection' \
  'ros2 run mono2d_body_detection' \
  'mono2d_watchdog' \
  './sbin/nginx -p'
do
  hard_kill_pat "$pat"
done
fuser -k 8000/tcp 8011/tcp 8012/tcp 2>/dev/null || true
rm -f /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag \
  /tmp/ui_restart_pipeline.lock
sleep 2

ORBBEC_OK=0
if pgrep -f 'component_container.*camera_container' >/dev/null 2>&1; then
  ORBBEC_OK=1
  echo "orbbec camera_container already up — reuse"
fi

if [ "$ORBBEC_OK" != "1" ]; then
  echo "=== [1b] start Orbbec Gemini UDP ==="
  UDP_CFG=/tmp/fastdds_udp_orbbec.xml
  if [ ! -f "$UDP_CFG" ]; then
    cat >"$UDP_CFG" <<'XML'
<?xml version="1.0" encoding="UTF-8" ?>
<profiles xmlns="http://www.eprosima.com/XMLSchemas/fastRTPS_Profiles">
  <transport_descriptors>
    <transport_descriptor>
      <transport_id>udp_transport</transport_id>
      <type>UDPv4</type>
    </transport_descriptor>
  </transport_descriptors>
  <participant profile_name="participant_profile" is_default_profile="true">
    <rtps>
      <userTransports>
        <transport_id>udp_transport</transport_id>
      </userTransports>
      <useBuiltinTransports>false</useBuiltinTransports>
    </rtps>
  </participant>
</profiles>
XML
  fi
  set +u
  source /opt/ros/humble/setup.bash 2>/dev/null || true
  source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
  set -u
  export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
  export FASTRTPS_DEFAULT_PROFILES_FILE="$UDP_CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  : >/tmp/cup_stereo_pipeline.lock
  nohup bash -c '
    source /opt/ros/humble/setup.bash
    source /home/sunrise/ros2_ws/install/setup.bash
    export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
    export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
    export RMW_FASTRTPS_USE_QOS_FROM_XML=1
    : >/tmp/cup_stereo_pipeline.lock
    echo $$ >/tmp/cup_stereo_pipeline.pgid
    exec ros2 launch orbbec_camera gemini_330_series.launch.py \
      enable_color:=true enable_depth:=true enable_ir:=false \
      enable_point_cloud:=false enable_colored_point_cloud:=false \
      log_level:=warn
  ' >/tmp/cup_stereo_pipeline.log 2>&1 &
  for i in 1 2 3 4 5 6 7 8; do
    sleep 3
    if timeout 6 ros2 topic hz /camera/color/image_raw 2>&1 | grep -q "average rate"; then
      echo "COLOR_OK=1 attempt=$i"
      break
    fi
  done
fi

echo "=== [2] Face Gemini + mouth (sync=1, RAW color @5fps — never async/compressed) ==="
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FACE_BRIDGE_RELIABLE=1
# start_face_landmarks_gemini.sh hard-pins these; export explicitly so children
# of this script cannot re-poison later Relancer / mouth /resume paths.
export FACE_BRIDGE_FPS=5
export FACE_JPEG_QUALITY=45
export FACE_COLOR_COMPRESSED=0
export FACE_IS_SYNC_MODE=1
unset FACE_ALLOW_OVERRIDE 2>/dev/null || true
bash /home/sunrise/start_face_landmarks_gemini.sh
sleep 3

echo "=== [3] cup via start_cup_seek (full grasp env; replaces face-script cup) ==="
if [ -f /tmp/cup_stereo_distance.pid ]; then
  old=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
  [ -n "$old" ] && kill -9 "$old" 2>/dev/null || true
  rm -f /tmp/cup_stereo_distance.pid
fi
hard_kill_pat 'cup_stereo_distance.py'
fuser -k 8012/tcp 2>/dev/null || true
sleep 1
export AIRBOT_GRASP_Z_M=0.25
export AIRBOT_GRASP_PUSH_M=0.39
export AIRBOT_GRASP_RETREAT_M=0.39
export AIRBOT_GRASP_LIFT_M=0.05
export AIRBOT_CAM_SX=-1.0
export CUP_KEEP_YOLO_WARM=1
export CUP_PRELOAD_YOLO=1
bash /home/sunrise/start_cup_seek.sh
sleep 4

echo "=== [4] ensure manual UI :8014 ==="
if ! curl -sS --max-time 2 -o /dev/null http://127.0.0.1:8014/api/status; then
  bash /home/sunrise/start_airbot_manual_ui.sh
  sleep 2
fi

echo "=== [5] verify ==="
ss -ltn | grep -E '8000|8011|8012|8014' || true
echo "pids bridge=$(cat /tmp/gemini_bridge_960.pid 2>/dev/null) mouth=$(cat /tmp/mouth_open_alert.pid 2>/dev/null) cup=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null) ui=$(cat /tmp/airbot_manual_ui.pid 2>/dev/null)"
F8000=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8000/TogetheROS/ || echo 000)
F8011=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8011/ || echo 000)
F8012=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8012/ || echo 000)
F8014=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8014/ || echo 000)
echo "HTTP face=$F8000 mouth=$F8011 cup=$F8012 ui=$F8014"
curl -sS --max-time 2 http://127.0.0.1:8011/status 2>/dev/null | head -c 400; echo
tail -8 /tmp/cup_stereo_distance.log 2>/dev/null || true
tail -5 /tmp/gemini_bridge_960.log 2>/dev/null || true
echo "==== $(date -Iseconds) relancer_stack_now END ===="
echo "READY face=$F8000 mouth=$F8011 cup=$F8012 ui=$F8014"
