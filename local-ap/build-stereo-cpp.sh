#!/usr/bin/env bash
set +u
sed -i 's/\r$//' /tmp/vigi-encode-stereo.cpp /tmp/vigi-encode-stereo.sh /tmp/vigi_tap.h /tmp/CMakeLists-stereo.txt

# Free RAM / CSI before compile and before starting stereo.
while read -r pid cmd; do
  case "$cmd" in
    *build-stereo-cpp*) ;;
    *vigi-encode-stereo*|*vigi-stereo-bridge*|*vigi-encode-x264*|\
    *vigi-encode-pose*|*vigi-encode-yolo*|*vigi-encode-rdk*|\
    *stereonet_model*|*mipi_cam_dual*|*mipi_cam\ --ros*)
      kill -9 "$pid" 2>/dev/null || true
      ;;
  esac
done < <(ps -eo pid=,args=)
rm -f /tmp/vigi-stereo.lock /tmp/vigi-stereo.pgid
sleep 1

cp /tmp/vigi-encode-stereo.cpp /usr/local/vigiclient/vigi-encode-stereo.cpp
cp /tmp/vigi-encode-stereo.sh /usr/local/vigiclient/vigi-encode-stereo.sh
cp /tmp/vigi_tap.h /usr/local/vigiclient/vigi_tap.h
rm -f /usr/local/vigiclient/vigi-stereo-bridge.py
chmod +x /usr/local/vigiclient/vigi-encode-stereo.sh

mkdir -p /tmp/vigi-stereo-src
cp /tmp/vigi-encode-stereo.cpp /tmp/vigi-stereo-src/vigi-encode-stereo.cpp
cp /tmp/vigi_tap.h /tmp/vigi-stereo-src/vigi_tap.h
cp /tmp/CMakeLists-stereo.txt /tmp/vigi-stereo-src/CMakeLists.txt

export CMAKE_PREFIX_PATH="/opt/ros/humble:/opt/tros/humble${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
if [[ -f /opt/ros/humble/setup.bash ]]; then
  source /opt/ros/humble/setup.bash
fi
if [[ -f /opt/tros/humble/setup.bash ]]; then
  source /opt/tros/humble/setup.bash
fi

set -e
# Reuse object file if the previous compile finished.
if [[ ! -x /tmp/vigi-stereo-build/vigi-encode-stereo ]]; then
  cmake -S /tmp/vigi-stereo-src -B /tmp/vigi-stereo-build -DCMAKE_BUILD_TYPE=Release
  cmake --build /tmp/vigi-stereo-build -j1
fi
cp /tmp/vigi-stereo-build/vigi-encode-stereo /usr/local/vigiclient/vigi-encode-stereo
chmod +x /usr/local/vigiclient/vigi-encode-stereo
ls -l /usr/local/vigiclient/vigi-encode-stereo

set +e
export VIGI_PORT=8043 VIGI_TAP_PORT=8050
export LD_LIBRARY_PATH="/usr/hobot/lib:/usr/lib:/opt/ros/humble/lib:/opt/tros/humble/lib:${LD_LIBRARY_PATH}"
nohup /usr/local/vigiclient/vigi-encode-stereo.sh 640 480 10 800000 \
  >/tmp/vigi-stereo.log 2>&1 &
sleep 16
echo '=== enc ==='
pgrep -a vigi-encode-stereo || echo NONE
pgrep -a vigi-stereo-bridge && echo PY_STILL_THERE || echo PY_GONE
echo '=== log ==='
tail -40 /tmp/vigi-stereo.log
