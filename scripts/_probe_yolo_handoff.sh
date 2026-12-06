#!/usr/bin/env bash
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u

echo '=== cup log yolo ==='
grep -E 'YOLO|seek|attente|gobelet|Face|Gemini|IDLE|error|Error|loaded|loading|pause' /tmp/cup_stereo_distance.log | tail -60

echo '=== status json history tip ==='
cat /tmp/cup_seek_status.json
echo

echo '=== force flag test ==='
# Write mouth flag and see if cup reacts within 3s
rm -f /tmp/mouth_open_alert.flag
echo -e "alert=1\nts=$(date +%s)\nratio=0.5\nheld_s=3.0\nhold_s=3.0" >/tmp/mouth_open_alert.flag
sleep 3
echo 'after flag:'
cat /tmp/cup_seek_status.json
echo
grep -E 'YOLO|seek|flag|pause|loaded|loading' /tmp/cup_stereo_distance.log | tail -15
ls -la /tmp/face_bpu_pause.flag /tmp/cup_seek_active.flag 2>&1
