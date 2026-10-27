#!/usr/bin/env bash
set +u
sed -i 's/\r$//' /tmp/vigi-encode-stereo.sh
cp /tmp/vigi-encode-stereo.sh /usr/local/vigiclient/vigi-encode-stereo.sh
chmod +x /usr/local/vigiclient/vigi-encode-stereo.sh

# SIGKILL the wrapper so its trap does not tear down mipi/stereonet.
while read -r pid cmd; do
  case "$cmd" in
    *restart-cpp-enc*) ;;
    *vigi-encode-stereo.sh*|*vigi-encode-stereo\ 640*)
      kill -9 "$pid" 2>/dev/null || true
      ;;
  esac
done < <(ps -eo pid=,args=)
sleep 1

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
export VIGI_PORT=8043 VIGI_TAP_PORT=8050
export LD_LIBRARY_PATH="/usr/hobot/lib:/usr/lib:/opt/ros/humble/lib:/opt/tros/humble/lib:${LD_LIBRARY_PATH}"
nohup stdbuf -oL -eL /usr/local/vigiclient/vigi-encode-stereo 640 480 10 800000 \
  --ros-args -r /StereoNetNode/compare_stereonet_visual:=/StereoNetNode/stereonet_visual \
  >>/tmp/vigi-stereo.log 2>&1 &
sleep 5
echo '=== enc ==='
pgrep -af '/usr/local/vigiclient/vigi-encode-stereo' || echo NONE
echo '=== stereonet ==='
pgrep -af stereonet_model_node | head -2
echo '=== log ==='
tail -20 /tmp/vigi-stereo.log
