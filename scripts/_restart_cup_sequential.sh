#!/usr/bin/env bash
# Restart cup in sequential mode (no YOLO until mouth alert).
set +e
python3 /home/sunrise/_fix_crlf.py >/dev/null 2>&1
rm -f /tmp/cup_seek_active.flag /tmp/mouth_open_alert.flag
# Avoid pkill -f self-match on the bash cmdline.
for pid in $(pgrep -f '/home/sunrise/[c]up_stereo_distance.py' || true); do
  kill "$pid" 2>/dev/null || true
done
sleep 2
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export CUP_REQUIRE_MOUTH=1
export CUP_START_GEMINI_AT_BOOT=0
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo "cup=$!"
sleep 4
echo '=== cup status ==='
cat /tmp/cup_seek_status.json 2>/dev/null || true
echo
if [[ -f /tmp/cup_seek_active.flag ]]; then echo FLAG=yes; else echo FLAG=no; fi
echo '=== mouth ==='
curl -s --max-time 2 http://127.0.0.1:8011/status || true
echo
echo '=== cup log ==='
grep -E 'IDLE|YOLO loaded|ready|seek start|mouth' /tmp/cup_stereo_distance.log | tail -20
echo '=== face log ==='
tail -6 /tmp/face_gemini_pipeline.log
