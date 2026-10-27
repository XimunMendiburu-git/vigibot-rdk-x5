#!/bin/bash
set -e
echo sunrise | sudo -S bash -c '
set +u
if [[ -f /opt/ros/humble/setup.bash ]]; then
  source /opt/ros/humble/setup.bash
fi
if [[ -f /opt/tros/humble/setup.bash ]]; then
  source /opt/tros/humble/setup.bash
fi
export CMAKE_PREFIX_PATH="/opt/ros/humble:/opt/tros/humble${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
set -e
tr -d "\r" < /tmp/vigi-encode-stereo.cpp > /usr/local/vigiclient/vigi-encode-stereo.cpp
tr -d "\r" < /tmp/vigi-encode-stereo.sh > /usr/local/vigiclient/vigi-encode-stereo.sh
tr -d "\r" < /tmp/vigi_tap.h > /usr/local/vigiclient/vigi_tap.h
chmod +x /usr/local/vigiclient/vigi-encode-stereo.sh

mkdir -p /tmp/vigi-stereo-src
cp /usr/local/vigiclient/vigi-encode-stereo.cpp /tmp/vigi-stereo-src/
cp /usr/local/vigiclient/vigi_tap.h /tmp/vigi-stereo-src/
if [[ -f /tmp/CMakeLists-stereo.txt ]]; then
  tr -d "\r" < /tmp/CMakeLists-stereo.txt > /tmp/vigi-stereo-src/CMakeLists.txt
fi
rm -rf /tmp/vigi-stereo-build
cmake -S /tmp/vigi-stereo-src -B /tmp/vigi-stereo-build -DCMAKE_BUILD_TYPE=Release
cmake --build /tmp/vigi-stereo-build -j2
cp /tmp/vigi-stereo-build/vigi-encode-stereo /usr/local/vigiclient/vigi-encode-stereo
chmod +x /usr/local/vigiclient/vigi-encode-stereo
ls -l /usr/local/vigiclient/vigi-encode-stereo
'
echo "build OK"
