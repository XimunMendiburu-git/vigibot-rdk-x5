#!/usr/bin/env bash
echo "=== dpkg files rclcpp (head) ==="
dpkg -L ros-humble-rclcpp | head -40
echo "=== hpp ==="
ls /opt/ros/humble/include/rclcpp/rclcpp/rclcpp.hpp
echo "=== pc dirs ==="
ls /opt/ros/humble/lib/aarch64-linux-gnu/pkgconfig 2>/dev/null | head
ls /opt/ros/humble/lib/pkgconfig 2>/dev/null | head
find /opt/ros/humble -name 'rclcpp.pc' 2>/dev/null
echo "=== cmake ==="
ls /opt/ros/humble/share/rclcpp/cmake/rclcppConfig.cmake
echo "=== so ==="
ls /opt/ros/humble/lib/aarch64-linux-gnu/librclcpp.so* 2>/dev/null
ls /opt/ros/humble/lib/librclcpp.so* 2>/dev/null
echo "=== opencv ==="
pkg-config --modversion opencv4 || true
ls /usr/include/opencv4/opencv2/core.hpp 2>/dev/null
echo "=== cmake bin ==="
which cmake
cmake --version | head -1
