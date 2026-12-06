#!/usr/bin/env bash
# Hard recover Face (Gemini) + Orbbec UDP + mouth/cup + manual UI.
# Safe for usb0: never touch networking.
set +e
LOG=/tmp/hard_recover_board.log
exec > >(tee -a "$LOG") 2>&1
echo "==== $(date -Iseconds) HARD RECOVER BEGIN ===="
export HOME=/home/sunrise
export AIRBOT_R_TCP_CAM="${AIRBOT_R_TCP_CAM:-0,0,1,1,0,0,0,-1,0}"
export AIRBOT_CAM_MODE="${AIRBOT_CAM_MODE:-tcp}"
export AIRBOT_CAM_PRESET="${AIRBOT_CAM_PRESET:-gemini_wrist_v1}"

echo "=== [1] stop competing face/MIPI/UI (keep usb0) ==="
# Kill MIPI face path (wrong) and stale stacks
for pat in \
  'body_det_face_landmarks_det.launch.py' \
  'ros2 launch face_landmarks_detection' \
  '/opt/tros/humble/lib/mipi_cam/mipi_cam' \
  'start_face_landmarks.sh' \
  'airbot_manual_ui.py' \
  'mono2d_watchdog' \
  'gemini_bridge_960.py' \
  'face_gemini_pipeline.py' \
  '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' \
  '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' \
  'hobot_codec_republish' \
  '/opt/tros/humble/lib/websocket/websocket' \
  'ros2 launch websocket' \
  'ros2 launch hobot_codec' \
  'cup_stereo_distance.py' \
  'mouth_open_alert.py' \
  'ros2 launch orbbec_camera' \
  'start_gemini_cup_pipeline'
do
  pgrep -af "$pat" | awk '{print $1}' | while read -r p; do
    kill -9 "$p" 2>/dev/null || true
  done
done
# camera_container for orbbec only
pgrep -af 'component_container.*camera_container' | awk '{print $1}' | while read -r p; do
  kill -9 "$p" 2>/dev/null || true
done
fuser -k 8000/tcp 8011/tcp 8012/tcp 8014/tcp 2>/dev/null || true
pgrep -af './sbin/nginx -p' | awk '{print $1}' | while read -r p; do kill "$p" 2>/dev/null || true; done
rm -f /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag \
  /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid
sleep 3

echo "=== [2] clean FastDDS SHM locks + UDP profile ==="
rm -f /dev/shm/fastrtps_* 2>/dev/null || true
UDP_CFG=/tmp/fastdds_udp_orbbec.xml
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

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null || true
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE="$UDP_CFG"
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

echo "=== [3] restart Orbbec Gemini color+depth (UDP) ==="
: > /tmp/cup_stereo_pipeline.lock
echo $$ > /tmp/cup_stereo_pipeline.pgid
nohup bash -c '
  source /opt/ros/humble/setup.bash
  source /home/sunrise/ros2_ws/install/setup.bash
  export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
  export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  : > /tmp/cup_stereo_pipeline.lock
  echo $$ > /tmp/cup_stereo_pipeline.pgid
  exec ros2 launch orbbec_camera gemini_330_series.launch.py \
    enable_color:=true enable_depth:=true enable_ir:=false \
    enable_point_cloud:=false enable_colored_point_cloud:=false \
    log_level:=warn
' >/tmp/cup_stereo_pipeline.log 2>&1 &
echo "orbbec_bg=$!"
sleep 18

COLOR_OK=0
for i in 1 2 3 4 5; do
  echo "--- color hz attempt $i ---"
  if timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | tee /tmp/hz_color_try.log | grep -q "average rate"; then
    COLOR_OK=1
    break
  fi
  sleep 3
done
echo "COLOR_OK=$COLOR_OK"
timeout 6 ros2 topic hz /camera/depth/image_raw 2>&1 | head -8 || echo NO_DEPTH_HZ
tail -25 /tmp/cup_stereo_pipeline.log

if [ "$COLOR_OK" != "1" ]; then
  echo "WARN: color topic still dead — USB reset once"
  # soft USB rebind if device present
  if [ -e /sys/bus/usb/devices/2-1.2/authorized ]; then
    echo 0 | tee /sys/bus/usb/devices/2-1.2/authorized >/dev/null 2>&1 || true
    sleep 1
    echo 1 | tee /sys/bus/usb/devices/2-1.2/authorized >/dev/null 2>&1 || true
    sleep 3
  fi
  pgrep -af 'ros2 launch orbbec_camera|component_container.*camera_container' | awk '{print $1}' | while read -r p; do
    kill -9 "$p" 2>/dev/null || true
  done
  sleep 2
  rm -f /dev/shm/fastrtps_* 2>/dev/null || true
  nohup bash -c '
    source /opt/ros/humble/setup.bash
    source /home/sunrise/ros2_ws/install/setup.bash
    export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
    export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
    export RMW_FASTRTPS_USE_QOS_FROM_XML=1
    : > /tmp/cup_stereo_pipeline.lock
    echo $$ > /tmp/cup_stereo_pipeline.pgid
    exec ros2 launch orbbec_camera gemini_330_series.launch.py \
      enable_color:=true enable_depth:=true enable_ir:=false \
      enable_point_cloud:=false enable_colored_point_cloud:=false \
      log_level:=warn
  ' >/tmp/cup_stereo_pipeline.log 2>&1 &
  sleep 20
  timeout 10 ros2 topic hz /camera/color/image_raw 2>&1 | head -10 || echo STILL_NO_COLOR
fi

echo "=== [4] start Face Gemini stack (bridge+codec+mono2d+landmarks+ws+mouth+cup) ==="
# Ensure ui_restart uses gemini path going forward
if [ -f /home/sunrise/ui_restart_pipeline.sh ]; then
  sed -i 's|bash /home/sunrise/start_face_landmarks.sh|bash /home/sunrise/start_face_landmarks_gemini.sh|g' \
    /home/sunrise/ui_restart_pipeline.sh
fi
bash /home/sunrise/start_face_landmarks_gemini.sh
sleep 5

echo "=== [5] inject overlay on TogetheROS ==="
if [ -x /home/sunrise/inject_mouth_overlay.sh ]; then
  echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || \
    bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi

echo "=== [6] restart airbot_manual_ui :8014 (keep R_tcp_cam / grasp) ==="
export AIRBOT_UI_CLIENT="rdk-x5-manual-ui-$$"
export AIRBOT_DRY_RUN=0
export AIRBOT_FORCE_LIVE=1
export AIRBOT_HOME_MAX_VEL=0.05
export AIRBOT_HOME_ACCEL=0.08
export AIRBOT_HOME_VEL_SCALE=0.12
bash /home/sunrise/start_airbot_manual_ui.sh
sleep 2

echo "=== [7] verify ==="
echo "usb0: $(ip -br addr show usb0)"
for u in \
  'http://127.0.0.1:8000/TogetheROS/' \
  'http://127.0.0.1:8011/' \
  'http://127.0.0.1:8012/' \
  'http://127.0.0.1:8014/' \
  'http://127.0.0.1:8014/api/status'
do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$u" || echo ERR)
  echo "HTTP $code  $u"
done
echo "--- procs ---"
pgrep -af 'gemini_bridge_960|mono2d_body|face_landmarks_detection|websocket|nginx|mouth_open|cup_stereo|airbot_manual|orbbec_camera|camera_container' | grep -v 'pgrep -af' | head -40
echo "--- bridge log ---"
tail -15 /tmp/gemini_bridge_960.log
echo "--- color hz final ---"
timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | head -10 || echo NO_COLOR
echo "--- hbmem /image ---"
timeout 6 ros2 topic hz /image 2>&1 | head -8 || echo NO_IMAGE
echo "--- mouth status ---"
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
echo "--- ui status ---"
curl -s --max-time 3 http://127.0.0.1:8014/api/status | head -c 800; echo
echo "--- estop / freedrive hints ---"
curl -s --max-time 3 http://127.0.0.1:8014/api/status 2>/dev/null | python3 -c '
import sys,json
try:
  d=json.load(sys.stdin)
  s=d.get("status",d)
  print("dry_run", s.get("dry_run"))
  print("last_error", s.get("last_error"))
  print("last_ok", s.get("last_ok"))
  print("estop", s.get("estop") or s.get("e_stop") or (s.get("arm") or {}).get("estop"))
  print("freedrive", s.get("freedrive") or (s.get("arm") or {}).get("freedrive"))
except Exception as e:
  print("parse_fail", e)
' 2>/dev/null || true
echo "==== $(date -Iseconds) HARD RECOVER END ===="
