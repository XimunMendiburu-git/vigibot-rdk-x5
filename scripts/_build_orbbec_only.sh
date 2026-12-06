#!/bin/bash
# Low-RAM Orbbec build for RDK X5. CRLF-safe (no continued lines).
set +e
LOG=/tmp/install_orbbec_gemini.log
exec >>"$LOG" 2>&1
echo "==== $(date -Iseconds) Orbbec build (no tests, j1) ===="

# Stop previous builds
pgrep -af 'colcon build|cmake --build.*/orbbec' | awk '{print $1}' | while read -r p; do
  kill -9 "$p" 2>/dev/null || true
done

# Free RAM: pause Face Landmarks / cup during compile
pgrep -af 'face_landmarks|mono2d_body|hobot_codec|cup_stereo_distance|mouth_open_alert|websocket|mipi_cam --ros' | awk '{print $1}' | while read -r p; do
  kill -9 "$p" 2>/dev/null || true
done
sync
sleep 2
free -h

export DEBIAN_FRONTEND=noninteractive
export MAKEFLAGS="-j1"
set +u
source /opt/ros/humble/setup.bash
set -u
cd /home/sunrise/ros2_ws

colcon build --packages-select orbbec_camera_msgs orbbec_camera --parallel-workers 1 --executor sequential --cmake-args -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF
rc=$?

if [ $rc -ne 0 ]; then
  echo "retry after drop caches"
  echo sunrise | sudo -S sh -c 'sync; echo 3 > /proc/sys/vm/drop_caches' || true
  free -h
  colcon build --packages-select orbbec_camera --parallel-workers 1 --executor sequential --cmake-args -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF
  rc=$?
fi

set +u
source /home/sunrise/ros2_ws/install/setup.bash
set -u
ros2 pkg prefix orbbec_camera
ls /home/sunrise/ros2_ws/install/orbbec_camera/share/orbbec_camera/launch | head
if [ $rc -eq 0 ]; then
  echo "==== $(date -Iseconds) Orbbec install done ===="
else
  echo "==== $(date -Iseconds) Orbbec install FAILED rc=$rc ===="
fi

# Restore Face + mouth + cup
bash /home/sunrise/start_face_landmarks.sh
sleep 4
bash /home/sunrise/start_mouth_open_alert.sh
bash /home/sunrise/start_cup_seek.sh
exit $rc
