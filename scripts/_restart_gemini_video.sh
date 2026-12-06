#!/usr/bin/env bash
set -e
sed -i 's/\r$//' /home/sunrise/cup_stereo_distance.py /home/sunrise/start_gemini_cup_pipeline.sh || true
chmod +x /home/sunrise/start_gemini_cup_pipeline.sh

pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_pipeline.pgid /tmp/cup_stereo_pipeline.lock 2>/dev/null || true
pkill -f 'orbbec_camera' 2>/dev/null || true
sleep 2

set +u
# shellcheck disable=SC1091
source /opt/ros/humble/setup.bash
# shellcheck disable=SC1091
source /opt/tros/humble/setup.bash 2>/dev/null || true
if [[ -f /home/sunrise/ros2_ws/install/setup.bash ]]; then
  # shellcheck disable=SC1091
  source /home/sunrise/ros2_ws/install/setup.bash
fi
set -u

nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo "cup_pid=$!"
sleep 12

echo '=== procs ==='
ps -ef | grep -E 'cup_stereo|orbbec|gemini_330' | grep -v grep || true
echo '=== gemini log ==='
tail -25 /tmp/cup_stereo_pipeline.log 2>/dev/null || true
echo '=== cup log ==='
tail -30 /tmp/cup_stereo_distance.log 2>/dev/null || true
echo '=== topics ==='
timeout 10 ros2 topic list 2>/dev/null | grep -E 'camera|color|depth' | head -40 || true
echo '=== mjpeg ==='
timeout 4 curl -s http://127.0.0.1:8012/stream.mjpg 2>/dev/null | wc -c || true
echo '=== status ==='
python3 - <<'PY'
import json
try:
    print(json.load(open('/tmp/cup_seek_status.json')))
except Exception as e:
    print('no status', e)
PY
