#!/usr/bin/env bash
set +u
sed -i 's/\r$//' /tmp/CMakeLists-stereo.txt
cp /tmp/CMakeLists-stereo.txt /tmp/vigi-stereo-src/CMakeLists.txt
if [[ -f /opt/ros/humble/setup.bash ]]; then
  source /opt/ros/humble/setup.bash
fi
if [[ -f /opt/tros/humble/setup.bash ]]; then
  source /opt/tros/humble/setup.bash
fi
export CMAKE_PREFIX_PATH="/opt/ros/humble:/opt/tros/humble${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
set -e
cmake -S /tmp/vigi-stereo-src -B /tmp/vigi-stereo-build -DCMAKE_BUILD_TYPE=Release
cmake --build /tmp/vigi-stereo-build -j1
cp /tmp/vigi-stereo-build/vigi-encode-stereo /usr/local/vigiclient/vigi-encode-stereo
chmod +x /usr/local/vigiclient/vigi-encode-stereo
ls -l /usr/local/vigiclient/vigi-encode-stereo
rm -f /usr/local/vigiclient/vigi-stereo-bridge.py
set +e
export VIGI_PORT=8043 VIGI_TAP_PORT=8050
export LD_LIBRARY_PATH="/usr/hobot/lib:/usr/lib:/opt/ros/humble/lib:/opt/tros/humble/lib:${LD_LIBRARY_PATH}"
nohup /usr/local/vigiclient/vigi-encode-stereo.sh 640 480 10 800000 \
  >/tmp/vigi-stereo.log 2>&1 &
sleep 16
echo '=== enc ==='
pgrep -af 'vigi-encode-stereo' || echo NONE
pgrep -af 'vigi-stereo-bridge' && echo PY_STILL_THERE || echo PY_GONE
echo '=== log ==='
tail -40 /tmp/vigi-stereo.log
