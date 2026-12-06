#!/usr/bin/env bash
# Aggressive DDS SHM cleanup + restart Gemini + mouth/cup/UI.
set +e
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/scripts:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
export AIRBOT_CAM_MODE=tcp
export AIRBOT_CAM_PRESET=gemini_wrist_v1
export AIRBOT_CAM_SX=-1.0 AIRBOT_CAM_SY=1.0 AIRBOT_CAM_SZ=1.0
export AIRBOT_R_TCP_CAM="0,0,1,1,0,0,0,-1,0"
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

echo "=== /dev/shm usage ==="
df -h /dev/shm
echo "shm_files=$(ls /dev/shm 2>/dev/null | wc -l)"

echo "=== stop cup/mouth/ui/orbbec/bridge (keep face BPU) ==="
kill $(cat /tmp/cup_stereo_distance.pid 2>/dev/null) 2>/dev/null
kill $(cat /tmp/mouth_open_alert.pid 2>/dev/null) 2>/dev/null
kill $(cat /tmp/airbot_manual_ui.pid 2>/dev/null) 2>/dev/null
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null
pkill -f 'airbot_manual_ui.py' 2>/dev/null
pkill -f 'gemini_bridge_960.py' 2>/dev/null
pkill -f 'ros2 launch orbbec_camera' 2>/dev/null
pkill -9 -f 'component_container' 2>/dev/null
pkill -f 'start_gemini_cup_pipeline' 2>/dev/null
fuser -k 8011/tcp 2>/dev/null
fuser -k 8012/tcp 2>/dev/null
fuser -k 8014/tcp 2>/dev/null
sleep 2

echo "=== wipe FastDDS SHM ==="
rm -f /dev/shm/fastrtps_* /dev/shm/sem.fastrtps* /dev/shm/fast_datasharing_* 2>/dev/null
find /dev/shm -maxdepth 1 \( -name '*fastrtps*' -o -name '*fast_datasharing*' -o -name 'sem.*' \) -delete 2>/dev/null
sleep 1
echo "shm_files_after=$(ls /dev/shm 2>/dev/null | wc -l)"
df -h /dev/shm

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

source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null

echo "=== start orbbec UDP ==="
rm -f /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid
nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp \
  FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml \
  RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
  bash -c 'source /opt/ros/humble/setup.bash; source /home/sunrise/ros2_ws/install/setup.bash; : >/tmp/cup_stereo_pipeline.lock; echo $$ >/tmp/cup_stereo_pipeline.pgid; exec ros2 launch orbbec_camera gemini_330_series.launch.py enable_color:=true enable_depth:=true enable_ir:=false enable_point_cloud:=false enable_colored_point_cloud:=false log_level:=info' \
  >/tmp/cup_stereo_pipeline.log 2>&1 &
echo orbbec_launcher=$!
sleep 22

echo "=== color hz ==="
timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | head -12
echo "=== camera_info ==="
timeout 5 ros2 topic echo /camera/color/camera_info --once 2>&1 | head -20
echo "=== log ==="
tail -30 /tmp/cup_stereo_pipeline.log

echo "=== restart bridge ==="
nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp \
  FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml \
  RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
  python3 /home/sunrise/gemini_bridge_960.py >/tmp/gemini_bridge_960.log 2>&1 &
echo $! >/tmp/gemini_bridge_960.pid
echo bridge=$(cat /tmp/gemini_bridge_960.pid)
sleep 3
tail -8 /tmp/gemini_bridge_960.log

echo "=== restart mouth + cup ==="
export CUP_FORCE_DEMO=0 CUP_ALLOW_DEMO_FALLBACK=1 CUP_REQUIRE_MOUTH=1
export AIRBOT_FOLLOW_ONLY=0 AIRBOT_ENABLE=1 AIRBOT_FORCE_LIVE=1 AIRBOT_DRY_RUN=0
bash /home/sunrise/start_mouth_open_alert.sh
bash /home/sunrise/start_cup_seek.sh
sleep 2
bash /home/sunrise/start_airbot_manual_ui.sh
sleep 3

echo "=== final ==="
timeout 6 ros2 topic hz /camera/color/image_raw 2>&1 | head -8
timeout 5 ros2 topic hz /image 2>&1 | head -6
tail -5 /tmp/gemini_bridge_960.log
cat /tmp/cup_seek_status.json; echo
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
curl -s --max-time 2 http://127.0.0.1:8014/api/status > /tmp/_ui.json
python3 -c 'import json;s=json.load(open("/tmp/_ui.json")).get("status",{});print("UI connected=",s.get("connected"),"armed=",s.get("armed"),"estop=",s.get("estop"));print("cam=",s.get("cam_extrinsic"));print("tcp=",s.get("tcp"))'
ss -ltn | grep -E '8000|8011|8012|8014'
ip -br addr show usb0
pgrep -af 'cup_stereo_distance|mouth_open_alert|airbot_manual_ui|orbbec_camera|gemini_bridge|component_container' | head -20
echo DONE
