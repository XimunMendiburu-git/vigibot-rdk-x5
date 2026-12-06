#!/usr/bin/env bash
# Full nuclear: stop ALL ROS participants, wipe FastDDS SHM, Orbbec UDP first, then Face UDP.
# Never touch usb0 networking. Keep R_tcp_cam / grasp settings.
set +e
LOG=/tmp/nuclear_recover.log
exec > >(tee -a "$LOG") 2>&1
echo "==== $(date -Iseconds) NUCLEAR RECOVER BEGIN ===="
export HOME=/home/sunrise
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/scripts:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
export AIRBOT_CAM_MODE=tcp
export AIRBOT_CAM_PRESET=gemini_wrist_v1
export AIRBOT_CAM_SX=-1.0 AIRBOT_CAM_SY=1.0 AIRBOT_CAM_SZ=1.0
export AIRBOT_R_TCP_CAM="0,0,1,1,0,0,0,-1,0"
export AIRBOT_FORCE_LIVE=1 AIRBOT_DRY_RUN=0
export AIRBOT_HOME_MAX_VEL=0.05 AIRBOT_HOME_ACCEL=0.08 AIRBOT_HOME_VEL_SCALE=0.12

echo "=== [1] stop ALL ROS / face / orbbec / ui ==="
for pat in \
  '_fix_orbbec_udp_now' \
  '_hard_recover_board' \
  'airbot_manual_ui.py' \
  'cup_stereo_distance.py' \
  'mouth_open_alert.py' \
  'gemini_bridge_960.py' \
  'mono2d_watchdog' \
  'body_det_face_landmarks' \
  'face_landmarks_detection' \
  'mono2d_body_detection' \
  'hobot_codec' \
  'websocket' \
  'ros2 launch' \
  'ros2 run' \
  'ros2 topic' \
  'orbbec_camera' \
  'component_container' \
  'start_gemini_cup_pipeline' \
  'start_face_landmarks' \
  'ros2cli.daemon' \
  'ros2-daemon'
do
  pgrep -af "$pat" | awk '{print $1}' | while read -r p; do
    kill -9 "$p" 2>/dev/null || true
  done
done
pgrep -af './sbin/nginx -p' | awk '{print $1}' | while read -r p; do kill "$p" 2>/dev/null || true; done
fuser -k 8000/tcp 8011/tcp 8012/tcp 8014/tcp 2>/dev/null || true
rm -f /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag \
  /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid
sleep 3
# leftover?
pgrep -af 'ros2|orbbec|gemini_bridge|mono2d|face_landmarks|websocket|mouth_open|cup_stereo|airbot_manual' \
  | grep -v 'pgrep -af\|nuclear_recover' | head -20 || echo 'procs clean'

echo "=== [2] wipe FastDDS SHM (fastrtps + fast_datasharing) ==="
df -h /dev/shm
rm -f /dev/shm/fastrtps_* /dev/shm/sem.fastrtps* /dev/shm/fast_datasharing_* 2>/dev/null
find /dev/shm -maxdepth 1 \( -name '*fastrtps*' -o -name '*fast_datasharing*' -o -name 'sem.*' \) -delete 2>/dev/null
sleep 1
echo "shm_files=$(ls /dev/shm 2>/dev/null | wc -l)"
df -h /dev/shm

echo "=== [3] USB soft rebind (sudo) ==="
for d in /sys/bus/usb/devices/*/idVendor; do
  if [ "$(cat "$d" 2>/dev/null)" = "2bc5" ]; then
    base=$(dirname "$d")
    echo "rebind $base"
    echo sunrise | sudo -S sh -c "echo 0 >$base/authorized" 2>/dev/null
    sleep 2
    echo sunrise | sudo -S sh -c "echo 1 >$base/authorized" 2>/dev/null
  fi
done
sleep 4
lsusb | grep -i orbbec || echo NO_ORBBEC_AFTER_REBIND

cat >/tmp/fastdds_udp_orbbec.xml <<'XML'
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
  <data_writer profile_name="default publisher profile" is_default_profile="true">
    <qos>
      <publishMode><kind>ASYNCHRONOUS</kind></publishMode>
      <data_sharing><kind>OFF</kind></data_sharing>
    </qos>
    <historyMemoryPolicy>PREALLOCATED_WITH_REALLOC</historyMemoryPolicy>
  </data_writer>
  <data_reader profile_name="default subscription profile" is_default_profile="true">
    <qos>
      <data_sharing><kind>OFF</kind></data_sharing>
    </qos>
    <historyMemoryPolicy>PREALLOCATED_WITH_REALLOC</historyMemoryPolicy>
  </data_reader>
</profiles>
XML

export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null || true
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u

echo "=== [4] start Orbbec color+depth UDP ==="
nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp \
  FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml \
  RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
  bash -c 'source /opt/ros/humble/setup.bash; source /home/sunrise/ros2_ws/install/setup.bash; : >/tmp/cup_stereo_pipeline.lock; echo $$ >/tmp/cup_stereo_pipeline.pgid; exec ros2 launch orbbec_camera gemini_330_series.launch.py enable_color:=true enable_depth:=true enable_ir:=false enable_point_cloud:=false enable_colored_point_cloud:=false log_level:=info' \
  >/tmp/cup_stereo_pipeline.log 2>&1 &
echo orbbec_launcher=$!
sleep 22

COLOR_OK=0
for i in 1 2 3 4 5 6; do
  echo "--- color hz try $i ---"
  if timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | tee /tmp/hz_color_try.log | grep -q 'average rate'; then
    COLOR_OK=1
    cat /tmp/hz_color_try.log | head -8
    break
  fi
  sleep 2
done
echo COLOR_OK=$COLOR_OK
timeout 6 ros2 topic hz /camera/depth/image_raw 2>&1 | head -8 || true
tail -40 /tmp/cup_stereo_pipeline.log
pgrep -af 'orbbec_camera|camera_container' | head -10

if [ "$COLOR_OK" != "1" ]; then
  echo "FATAL: Orbbec still dead after nuclear — abort face restart"
  echo "usb0=$(ip -br addr show usb0)"
  exit 2
fi

echo "=== [5] Face stack UDP (bridge+codec+mono2d+landmarks+ws) ==="
# Prefer board script if present and executable
if [ -x /home/sunrise/_restart_face_udp.sh ]; then
  bash /home/sunrise/_restart_face_udp.sh
else
  RUN=/home/sunrise/face_landmarks_run
  mkdir -p "$RUN/config"
  cp -f /opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm "$RUN/config/" 2>/dev/null
  cp -f /opt/tros/humble/lib/mono2d_body_detection/config/multitask_body_head_face_hand_kps_960x544.hbm "$RUN/config/" 2>/dev/null
  cp -f /opt/tros/humble/lib/mono2d_body_detection/config/iou2*.json "$RUN/config/" 2>/dev/null
  cd "$RUN"
  nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml RMW_FASTRTPS_USE_QOS_FROM_XML=1 FACE_BRIDGE_FPS=5 FACE_JPEG_QUALITY=45 \
    python3 /home/sunrise/gemini_bridge_960.py >/tmp/gemini_bridge_960.log 2>&1 &
  echo $! >/tmp/gemini_bridge_960.pid
  sleep 2
  nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
    ros2 launch hobot_codec hobot_codec_decode.launch.py codec_in_mode:=ros codec_out_mode:=shared_mem codec_in_format:=jpeg codec_out_format:=nv12 codec_sub_topic:=/image codec_pub_topic:=/hbmem_img codec_input_framerate:=5 \
    >/tmp/face_codec.log 2>&1 &
  sleep 2
  nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
    ros2 run mono2d_body_detection mono2d_body_detection --ros-args --log-level warn -p is_shared_mem_sub:=1 -p ai_msg_pub_topic_name:=/hobot_mono2d_body_detection -p model_file_name:=config/multitask_body_head_face_hand_kps_960x544.hbm -p model_type:=0 -p image_gap:=1 \
    >/tmp/mono2d_body.log 2>&1 &
  sleep 2
  nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
    ros2 run face_landmarks_detection face_landmarks_detection --ros-args --log-level warn -p is_shared_mem_sub:=1 -p model_file_name:=/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm -p ai_msg_pub_topic_name:=/hobot_face_landmarks_detection -p ai_msg_sub_topic_name:=/hobot_mono2d_body_detection \
    >/tmp/face_landmarks.log 2>&1 &
  sleep 1
  nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
    ros2 launch websocket websocket.launch.py websocket_image_topic:=/image websocket_smart_topic:=/hobot_face_landmarks_detection websocket_only_show_image:=False websocket_output_fps:=0 \
    >/tmp/face_landmarks_gemini.log 2>&1 &
  sleep 5
fi

echo "=== [6] mouth + cup idle + overlay ==="
export CUP_REQUIRE_MOUTH=1 CUP_START_GEMINI_AT_BOOT=0 CUP_FREEZE_FACE=1
export CUP_FORCE_DEMO=0 CUP_ALLOW_DEMO_FALLBACK=0
export MOUTH_OPEN_THRESH=0.28 MOUTH_CLOSE_THRESH=0.16 MOUTH_OPEN_CONFIRM_N=3
if [ -x /home/sunrise/start_mouth_open_alert.sh ]; then
  bash /home/sunrise/start_mouth_open_alert.sh
else
  nohup python3 /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
fi
if [ -x /home/sunrise/start_cup_seek.sh ]; then
  bash /home/sunrise/start_cup_seek.sh
else
  nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
fi
if [ -x /home/sunrise/inject_mouth_overlay.sh ]; then
  echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || \
    bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi

echo "=== [7] airbot_manual_ui :8014 ==="
export AIRBOT_UI_CLIENT="rdk-x5-manual-ui-$$"
bash /home/sunrise/start_airbot_manual_ui.sh
sleep 2

echo "=== [8] VERIFY ==="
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
echo "--- hz ---"
timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | head -8
timeout 6 ros2 topic hz /image 2>&1 | head -6
echo "--- bridge ---"
tail -10 /tmp/gemini_bridge_960.log
echo "--- mouth ---"
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
echo "--- ui ---"
curl -s --max-time 3 http://127.0.0.1:8014/api/status | python3 -c '
import sys,json
d=json.load(sys.stdin); s=d.get("status",d)
print("connected", s.get("connected"), "armed", s.get("armed"), "estop", s.get("estop") or s.get("e_stop"))
print("freedrive", s.get("freedrive"))
print("last_error", s.get("last_error"))
print("last_ok", s.get("last_ok"))
print("cam", s.get("cam_extrinsic") or s.get("cam"))
' 2>/dev/null || curl -s --max-time 3 http://127.0.0.1:8014/api/status | head -c 500
echo
echo "--- procs ---"
pgrep -af 'gemini_bridge|orbbec|camera_container|mono2d|face_landmarks|websocket|nginx|mouth_open|cup_stereo|airbot_manual' | grep -v pgrep | head -30
ss -ltn | grep -E '8000|8011|8012|8014' || true
echo "==== $(date -Iseconds) NUCLEAR RECOVER END ===="
