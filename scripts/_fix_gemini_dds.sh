#!/usr/bin/env bash
# Fix Orbbec publish path: align FastDDS profile with Face stack, clear stale SHM locks.
set -euo pipefail

echo "=== stop orbbec only (keep face/mouth/cup/ui) ==="
pkill -f 'ros2 launch orbbec_camera' 2>/dev/null || true
pkill -9 -f 'component_container' 2>/dev/null || true
pkill -f 'start_gemini_cup_pipeline' 2>/dev/null || true
sleep 2
rm -f /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid

echo "=== clear fastrtps lock files (keep hobot fast_datasharing if possible) ==="
# Only remove broken FastRTPS port locks, not all hobot SHM
rm -f /dev/shm/fastrtps_* 2>/dev/null || true
ls /dev/shm/fastrtps* 2>/dev/null || echo 'no fastrtps locks'

SHM_CFG=/opt/tros/humble/lib/hobot_shm/config/shm_fastdds.xml
cat "$SHM_CFG"

# Write a small UDP-preferring profile as fallback if SHM keeps failing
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
# Prefer same SHM profile as Face so cup/mouth can see camera topics
if [[ -f "$SHM_CFG" ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE="$SHM_CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  echo "Using SHM profile $SHM_CFG"
else
  export FASTRTPS_DEFAULT_PROFILES_FILE="$UDP_CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  echo "Using UDP profile $UDP_CFG"
fi

echo "=== restart gemini with DDS profile ==="
# Bypass flock wrapper: launch directly so env exports apply
nohup bash -c '
  source /opt/ros/humble/setup.bash
  source /opt/tros/humble/setup.bash 2>/dev/null || true
  source /home/sunrise/ros2_ws/install/setup.bash
  export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
  export FASTRTPS_DEFAULT_PROFILES_FILE="'"$FASTRTPS_DEFAULT_PROFILES_FILE"'"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  # recreate lock for cup_stereo_distance awareness
  : > /tmp/cup_stereo_pipeline.lock
  echo $$ > /tmp/cup_stereo_pipeline.pgid
  exec ros2 launch orbbec_camera gemini_330_series.launch.py \
    enable_color:=true enable_depth:=true enable_ir:=false \
    enable_point_cloud:=false enable_colored_point_cloud:=false \
    log_level:=warn
' >/tmp/cup_stereo_pipeline.log 2>&1 &
echo "launch_bg=$!"
sleep 18

echo "=== probe topics with SAME env ==="
timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | head -10 || echo NO_COLOR_HZ
timeout 6 ros2 topic echo /camera/color/image_raw --once 2>&1 | head -12 || echo NO_COLOR_ECHO
timeout 5 ros2 topic hz /camera/depth/image_raw 2>&1 | head -6 || echo NO_DEPTH_HZ
echo "--- log ---"
tail -20 /tmp/cup_stereo_pipeline.log

# If still dead, retry with UDP-only
if ! timeout 4 ros2 topic echo /camera/color/camera_info --once 2>&1 | grep -q width; then
  echo "=== FALLBACK UDP transport ==="
  pkill -f 'ros2 launch orbbec_camera' 2>/dev/null || true
  pkill -9 -f 'component_container' 2>/dev/null || true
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
  sleep 18
  export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | head -10 || echo UDP_STILL_NO_HZ
  timeout 5 ros2 topic echo /camera/color/camera_info --once 2>&1 | head -20
  tail -15 /tmp/cup_stereo_pipeline.log
fi

echo "=== cup status ==="
cat /tmp/cup_seek_status.json; echo
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
ss -ltn | grep -E '8011|8012|8014'
ip -br addr show usb0
echo DONE
