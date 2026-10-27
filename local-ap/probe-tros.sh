#!/usr/bin/env bash
set +u
echo "=== include top ==="
ls /opt/tros/humble/include | head -50
echo "=== rclcpp tree ==="
ls /opt/tros/humble/include/rclcpp 2>/dev/null | head
ls /opt/tros/humble/include/rclcpp/rclcpp 2>/dev/null | head
find /opt/tros/humble/include -name 'rclcpp.hpp' 2>/dev/null
echo "=== sensor_msgs ==="
find /opt/tros/humble/include -name 'image.hpp' 2>/dev/null | head
echo "=== lib rclcpp ==="
ls /opt/tros/humble/lib/librclcpp* 2>/dev/null
ls /opt/tros/humble/lib/aarch64-linux-gnu/librclcpp* 2>/dev/null
echo "=== cmake rclcpp ==="
find /opt/tros/humble -name 'rclcppConfig.cmake' 2>/dev/null
echo "=== source setup ==="
source /opt/tros/humble/setup.bash
echo "AMENT_PREFIX_PATH=${AMENT_PREFIX_PATH}"
echo "CMAKE_PREFIX_PATH=${CMAKE_PREFIX_PATH}"
echo "LD_LIBRARY_PATH=${LD_LIBRARY_PATH}"
echo "=== pkg after source ==="
ls ${AMENT_PREFIX_PATH}/lib/pkgconfig 2>/dev/null | head
pkg-config --exists rclcpp && echo rclcpp_ok || echo rclcpp_no
echo "=== apt rclcpp ==="
dpkg -l | grep -E 'rclcpp|sensor-msgs' | head
echo "=== debs available ==="
apt-cache search rclcpp 2>/dev/null | head
echo "=== leftover ==="
pgrep -a vigi-encode || true
pgrep -a python3 || true
ls -l /usr/local/vigiclient/vigi-encode-stereo /usr/local/vigiclient/vigi-stereo-bridge.py 2>/dev/null
