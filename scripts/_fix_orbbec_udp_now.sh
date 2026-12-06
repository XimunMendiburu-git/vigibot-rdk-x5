#!/usr/bin/env bash
# Aggressive Orbbec revive: kill daemon, nuke FastDDS SHM, launch UDP-only.
set +e
LOG=/tmp/fix_orbbec_udp_now.log
exec > >(tee -a "$LOG") 2>&1
echo "==== $(date -Iseconds) FIX ORBBEC ===="

pkill -f '_hard_recover_board.sh' 2>/dev/null || true
pkill -f 'ros2 topic hz' 2>/dev/null || true
pkill -f 'ros2 topic echo' 2>/dev/null || true
pkill -f '_echo_face_rois' 2>/dev/null || true

pgrep -af 'ros2 launch orbbec_camera|component_container.*camera_container' \
  | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done

pkill -9 -f 'ros2cli.daemon' 2>/dev/null || true
pkill -9 -f 'ros2-daemon' 2>/dev/null || true
sleep 2

echo "=== nuke fastrtps shm ==="
rm -f /dev/shm/fastrtps_*
ls /dev/shm/fastrtps* 2>/dev/null || echo 'fastrtps clean'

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
</profiles>
XML

echo "=== USB ==="
lsusb | grep -i orbbec || echo NO_ORBBEC
ls -la /dev/video0 /dev/video1 2>/dev/null

echo "=== launch orbbec UDP ==="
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
    log_level:=info
' >/tmp/cup_stereo_pipeline.log 2>&1 &
echo launched=$!
sleep 22

echo "=== orbbec log ==="
tail -50 /tmp/cup_stereo_pipeline.log
echo "=== procs ==="
pgrep -af 'orbbec_camera|camera_container' | head -10

set +u
source /opt/ros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

echo "=== color hz ==="
timeout 10 ros2 topic hz /camera/color/image_raw 2>&1 | head -12 || echo NO_COLOR_HZ
echo "=== depth hz ==="
timeout 8 ros2 topic hz /camera/depth/image_raw 2>&1 | head -8 || echo NO_DEPTH_HZ
echo "=== camera_info ==="
timeout 5 ros2 topic echo /camera/color/camera_info --once 2>&1 | head -20 || echo NO_INFO

# If still dead, try color-only lower res via env (driver may still publish)
if ! timeout 4 ros2 topic echo /camera/color/camera_info --once 2>&1 | grep -q width; then
  echo "=== RETRY after USB authorized bounce ==="
  for d in /sys/bus/usb/devices/*/idVendor; do
    if [ "$(cat "$d" 2>/dev/null)" = "2bc5" ]; then
      base=$(dirname "$d")
      echo "rebind $base"
      echo 0 >"$base/authorized" 2>/dev/null || true
      sleep 2
      echo 1 >"$base/authorized" 2>/dev/null || true
    fi
  done
  sleep 4
  pgrep -af 'ros2 launch orbbec_camera|component_container.*camera_container' \
    | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
  sleep 2
  rm -f /dev/shm/fastrtps_*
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
      log_level:=info
  ' >/tmp/cup_stereo_pipeline.log 2>&1 &
  sleep 22
  timeout 10 ros2 topic hz /camera/color/image_raw 2>&1 | head -12 || echo STILL_NO_COLOR
  tail -30 /tmp/cup_stereo_pipeline.log
fi

echo "==== $(date -Iseconds) FIX ORBBEC END ===="
