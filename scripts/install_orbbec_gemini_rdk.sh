#!/bin/bash
# Install OrbbecSDK ROS2 (v2) for Gemini 335 on RDK X5 / Humble.
set -eo pipefail
WS="${ORBBEC_WS:-$HOME/ros2_ws}"
LOG=/tmp/install_orbbec_gemini.log
SUDO_PW="${SUDO_PW:-sunrise}"
exec > >(tee -a "$LOG") 2>&1
echo "==== $(date -Iseconds) Orbbec install begin ===="

sudo_run() {
  echo "$SUDO_PW" | sudo -S -E "$@"
}

export DEBIAN_FRONTEND=noninteractive
sudo_run apt-get update -y
sudo_run apt-get install -y \
  git build-essential cmake python3-pip python3-colcon-common-extensions \
  python3-rosdep python3-vcstool \
  libgflags-dev nlohmann-json3-dev libdw-dev libssl-dev \
  ros-humble-image-transport ros-humble-image-transport-plugins \
  ros-humble-compressed-image-transport ros-humble-image-publisher \
  ros-humble-camera-info-manager ros-humble-diagnostic-updater \
  ros-humble-diagnostic-msgs ros-humble-statistics-msgs \
  ros-humble-backward-ros ros-humble-cv-bridge \
  v4l-utils || true

# Ensure colcon is on PATH even if only pip-installed
if ! command -v colcon >/dev/null 2>&1; then
  pip3 install -U colcon-common-extensions || true
fi
hash -r || true
command -v colcon

mkdir -p "$WS/src"
cd "$WS/src"
if [[ ! -d OrbbecSDK_ROS2/.git ]]; then
  rm -rf OrbbecSDK_ROS2
  git clone --depth 1 -b v2-main https://github.com/orbbec/OrbbecSDK_ROS2.git \
    || git clone --depth 1 -b v2-main https://gitee.com/orbbecdeveloper/OrbbecSDK_ROS2.git
fi

if [[ -x OrbbecSDK_ROS2/orbbec_camera/scripts/install_udev_rules.sh ]]; then
  sudo_run bash OrbbecSDK_ROS2/orbbec_camera/scripts/install_udev_rules.sh || true
  sudo_run udevadm control --reload-rules || true
  sudo_run udevadm trigger || true
fi

set +u
# shellcheck disable=SC1091
source /opt/ros/humble/setup.bash
set -u

cd "$WS"
# RDK X5: avoid OOM during Orbbec C++ compile
export MAKEFLAGS="-j1"
colcon build --packages-select orbbec_camera_msgs orbbec_camera \
  --parallel-workers 1 --executor sequential \
  --event-handlers console_direct+ \
  --cmake-args -DCMAKE_BUILD_TYPE=Release

# shellcheck disable=SC1091
source "$WS/install/setup.bash"
ros2 pkg prefix orbbec_camera
ros2 launch orbbec_camera gemini_330_series.launch.py --show-args 2>&1 | head -80 || true

echo "lsusb Orbbec:"
lsusb | grep -i orbbec || true
echo "==== $(date -Iseconds) Orbbec install done ===="
echo "source $WS/install/setup.bash before launching"
