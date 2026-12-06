#!/bin/bash
# Full pipeline restart from UI button (Face Landmarks Gemini + mouth + cup + :8014).
# Invoked async by mouth_open_alert HTTP /restart — safe against pkill self-match.
# NEVER starts MIPI / start_face_landmarks.sh. Hard-kills camera consumers first.
set +e
LOG=/tmp/ui_restart_pipeline.log
exec >>"$LOG" 2>&1
echo "==== $(date -Iseconds) UI restart begin ===="
export HOME=/home/sunrise
MY_PID=$$
MY_PGID=$(ps -o pgid= -p "$MY_PID" 2>/dev/null | tr -d ' ')

# Delay so HTTP /restart can answer the browser first.
sleep 1

# Serialize overlapping Relancer clicks (idempotent).
# Note: children must not inherit FD 9 or the lock sticks forever after Relancer exits.
exec 9>/tmp/ui_restart_pipeline.lock
if ! flock -n 9; then
  echo "another Relancer already running — exit"
  exit 0
fi
# Close-on-exec for bash builtins is limited; unlock explicitly before long-lived spawns.

kill_pidfile() {
  local f="$1"
  if [ -f "$f" ]; then
    local p
    p="$(cat "$f" 2>/dev/null)"
    if [ -n "$p" ]; then
      kill -9 "$p" 2>/dev/null || true
    fi
    rm -f "$f"
  fi
}

hard_kill_pat() {
  local pat="$1"
  pgrep -af "$pat" 2>/dev/null | while read -r line; do
    local p="${line%% *}"
    [ -z "$p" ] && continue
    [ "$p" = "$MY_PID" ] && continue
    [ -n "$MY_PGID" ] && [ "$p" = "$MY_PGID" ] && continue
    # Never match this script / flock helper.
    case "$line" in
      *ui_restart_pipeline.sh*) continue ;;
    esac
    echo "  kill -9 $p  ($pat)"
    kill -9 "$p" 2>/dev/null || true
  done
}

echo "=== [1] hard-kill previous camera / face / codec / bridge / orbbec consumers ==="
# Prefer pidfiles first
kill_pidfile /tmp/cup_stereo_distance.pid
kill_pidfile /tmp/mouth_open_alert.pid
kill_pidfile /tmp/gemini_bridge_960.pid
kill_pidfile /tmp/face_gemini_pipeline.pid
kill_pidfile /tmp/hobot_codec_decode.pid
kill_pidfile /tmp/mono2d_watchdog.pid
kill_pidfile /tmp/mono2d_body.pid
kill_pidfile /tmp/face_landmarks_det.pid
kill_pidfile /tmp/face_landmarks_launch.pid
kill_pidfile /tmp/cup_stereo_pipeline.pgid

# Face / bridge / codec / websocket (Gemini path leftovers)
for pat in \
  'gemini_bridge_960.py' \
  'face_gemini_pipeline.py' \
  'gemini_to_hbmem.py' \
  'yolo_face_roi_pub.py' \
  'mono2d_watchdog' \
  'body_det_face_landmarks' \
  '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' \
  '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' \
  'hobot_codec_republish' \
  'hobot_image_pub' \
  '/opt/tros/humble/lib/websocket/websocket' \
  'ros2 launch face_landmarks_detection' \
  'ros2 launch websocket' \
  'ros2 launch hobot_codec' \
  'ros2 run face_landmarks_detection' \
  'ros2 run mono2d_body_detection' \
  'cup_stereo_distance.py' \
  '/home/sunrise/mouth_open_alert.py'
do
  hard_kill_pat "$pat"
done

# MIPI leftovers (must never keep CSI held)
for pat in \
  '/opt/tros/humble/lib/mipi_cam/mipi_cam' \
  'mipi_cam_dual' \
  'stereonet_model_node' \
  'start_stereo_cup_pipeline' \
  'start_face_landmarks.sh' \
  'ros2 launch mipi_cam' \
  'ros2 launch hobot_stereonet' \
  'body_det_face_landmarks_det.launch.py'
do
  hard_kill_pat "$pat"
done

# Orbbec / Gemini USB consumers (targeted — not all ROS containers)
for pat in \
  'ros2 launch orbbec_camera' \
  'start_gemini_cup_pipeline' \
  'gemini_330_series' \
  'component_container.*camera_container' \
  'orbbec_camera'
do
  hard_kill_pat "$pat"
done

# Stale ffmpeg holding V4L video nodes (not usb0 / networking)
for pat in \
  'ffmpeg.*video[0-9]' \
  'vigi-encode-gemini' \
  'vigi-encode-rdk' \
  'vigi-encode-x264' \
  'vigi-boot-video'
do
  hard_kill_pat "$pat"
done

# Face websocket nginx (TogetheROS :8000) — not system nginx
hard_kill_pat './sbin/nginx -p'
fuser -k 8000/tcp 8011/tcp 8012/tcp 2>/dev/null || true

rm -f /tmp/cup_seek_active.flag /tmp/cup_stereo_pipeline.lock \
  /tmp/cup_stereo_pipeline.pgid /tmp/cup_seek_status.json \
  /tmp/mouth_open_alert.flag /tmp/face_bpu_pause.flag \
  /tmp/face_landmarks_launch.pid

echo "=== [2] wait + verify old PIDs gone ==="
sleep 3
STALE=0
for needle in \
  gemini_bridge_960 \
  face_landmarks_detection \
  mono2d_body_detection \
  hobot_codec_republish \
  mipi_cam \
  'ros2 launch orbbec_camera' \
  camera_container
do
  left=$(pgrep -af "$needle" 2>/dev/null | grep -v 'ui_restart_pipeline' | grep -v "pgrep -af" || true)
  if [ -n "$left" ]; then
    echo "STALE still present ($needle):"
    echo "$left"
    STALE=1
    # Second pass hard kill
    echo "$left" | awk '{print $1}' | while read -r p; do
      [ "$p" = "$MY_PID" ] && continue
      kill -9 "$p" 2>/dev/null || true
    done
  fi
done
if [ "$STALE" = "1" ]; then
  sleep 2
fi
echo "remaining camera consumers (expect empty besides this script):"
pgrep -af 'gemini_bridge_960|mipi_cam|orbbec_camera|camera_container|face_landmarks_detection|hobot_codec' \
  | grep -v ui_restart_pipeline | grep -v 'pgrep -af' || echo "(none)"

# Light FastDDS SHM cleanup so Orbbec can rebind (do not touch networking)
rm -f /dev/shm/fastrtps_* /dev/shm/sem.fastrtps* /dev/shm/fast_datasharing_* 2>/dev/null || true

echo "=== [3] Orbbec Gemini UDP (free USB → republish color) ==="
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
source /opt/tros/humble/setup.bash 2>/dev/null || true
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE="$UDP_CFG"
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

: >/tmp/cup_stereo_pipeline.lock
# 9>&- : do not inherit Relancer flock FD (or lock sticks after script exits).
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
' 9>&- >/tmp/cup_stereo_pipeline.log 2>&1 &
echo "orbbec_launcher=$!"

COLOR_OK=0
for i in 1 2 3 4 5 6 7 8; do
  sleep 3
  echo "--- color topic attempt $i ---"
  if timeout 6 ros2 topic hz /camera/color/image_raw 2>&1 | tee /tmp/ui_restart_hz_color.log | grep -q "average rate"; then
    COLOR_OK=1
    break
  fi
done
echo "COLOR_OK=$COLOR_OK"
if [ "$COLOR_OK" != "1" ]; then
  echo "WARN: /camera/color not publishing yet — continue face stack anyway"
  tail -20 /tmp/cup_stereo_pipeline.log || true
fi

echo "=== [4] start Face Gemini stack (NEVER MIPI / never start_face_landmarks.sh) ==="
export FASTRTPS_DEFAULT_PROFILES_FILE="$UDP_CFG"
export RMW_FASTRTPS_USE_QOS_FROM_XML=1
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
# Clear poisoned FACE_* inherited from FPS experiments / old relancer (sync=0…).
export FACE_BRIDGE_FPS=5
export FACE_JPEG_QUALITY=45
export FACE_COLOR_COMPRESSED=0
export FACE_IS_SYNC_MODE=1
bash /home/sunrise/start_face_landmarks_gemini.sh 9>&-
sleep 5

if [ -x /home/sunrise/inject_mouth_overlay.sh ]; then
  echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh 9>&- 2>/dev/null || \
    bash /home/sunrise/inject_mouth_overlay.sh 9>&- 2>/dev/null || true
fi

echo "=== [5] start cup seek (was missing — Relancer used to leave :8012 dead) ==="
if [ -x /home/sunrise/start_cup_seek.sh ]; then
  bash /home/sunrise/start_cup_seek.sh 9>&- || echo "WARN: start_cup_seek failed"
  sleep 2
else
  echo "WARN: missing /home/sunrise/start_cup_seek.sh"
fi

echo "=== [6] ensure manual UI :8014 ==="
# Always (re)start UI so Relancer restores Guide main + Relancer button even if
# a previous cup cycle killed :8014, or a stale UI holds a bad lease.
export AIRBOT_UI_CLIENT="rdk-x5-manual-ui-$$"
export AIRBOT_FORCE_LIVE="${AIRBOT_FORCE_LIVE:-1}"
export AIRBOT_DRY_RUN="${AIRBOT_DRY_RUN:-0}"
export AIRBOT_CAM_MODE="${AIRBOT_CAM_MODE:-tcp}"
export AIRBOT_CAM_PRESET="${AIRBOT_CAM_PRESET:-gemini_wrist_v1}"
if [ -x /home/sunrise/start_airbot_manual_ui.sh ]; then
  bash /home/sunrise/start_airbot_manual_ui.sh 9>&-
  sleep 2
fi
if [ -x /home/sunrise/inject_manual_control_overlay.sh ]; then
  echo sunrise | sudo -S bash /home/sunrise/inject_manual_control_overlay.sh 9>&- 2>/dev/null || \
    bash /home/sunrise/inject_manual_control_overlay.sh 9>&- 2>/dev/null || true
fi

echo "=== [7] verify ==="
echo "usb0 (must stay up): $(ip -br addr show usb0 2>/dev/null || echo missing)"
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
echo "--- procs ---"
pgrep -af 'python3 /home/sunrise/(mouth_open_alert|cup_stereo_distance|gemini_bridge_960)|face_landmarks_detection|airbot_manual_ui|orbbec_camera|camera_container' \
  | grep -v 'pgrep -af' | head -25 || true
echo "--- NO mipi expected ---"
pgrep -af 'mipi_cam|start_face_landmarks\.sh' | grep -v 'pgrep -af' || echo "(no mipi — ok)"
echo "--- topics ---"
timeout 6 ros2 topic hz /camera/color/image_raw 2>&1 | head -8 || echo NO_COLOR
timeout 6 ros2 topic hz /image 2>&1 | head -8 || echo NO_IMAGE
curl -sS --max-time 2 http://127.0.0.1:8011/status || echo "status not up yet"
echo
curl -sS --max-time 2 -o /dev/null -w 'face:%{http_code}\n' http://127.0.0.1:8000/TogetheROS/ || true
curl -sS --max-time 2 -o /dev/null -w 'ui8014:%{http_code}\n' http://127.0.0.1:8014/ || true
# Drop flock so a later Relancer is not blocked by leftover holders.
flock -u 9 2>/dev/null || true
exec 9>&- 2>/dev/null || true
echo "==== $(date -Iseconds) UI restart done ===="
