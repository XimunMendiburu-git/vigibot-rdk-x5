cd /home/sunrise
pkill -f /home/sunrise/mouth_open_alert.py || true
sleep 1
bash /home/sunrise/start_mouth_open_alert.sh || true
sleep 1
bash /home/sunrise/inject_mouth_overlay.sh || true
sleep 1
echo === STATUS BEFORE ===
cat /tmp/cup_seek_status.json
echo
rm -f /tmp/airbot_estop.flag /tmp/mouth_open_alert.flag
sleep 0.5
echo "{\"src\":\"verify_mouth_grab\",\"ts\":$(date +%s)}" > /tmp/mouth_open_alert.flag
sleep 6
echo === STATUS AFTER FLAG ===
cat /tmp/cup_seek_status.json
echo
echo === LOG GRAB PATH ===
grep -E "YOLO seek|arm lease|AIRBOT ready|mode=GRAB|enter approach|enter grasp|mouth_flag|mouth_open|follow_only|BOUCHE" /tmp/cup_stereo_distance.log | tail -30
echo === HTTP 8011 ===
curl -s --max-time 2 http://127.0.0.1:8011/status
echo
echo === OVERLAY LABELS ===
curl -s --max-time 2 http://127.0.0.1:8011/overlay.js | grep -E "YOLO|PRISE|APPROCHE|BOUCHE" | head -15
echo === PROCS ===
pgrep -af "cup_stereo|mouth_open|mouth_approach|ee_teleop" | grep -v bash || true
echo === USB0 ===
ip -br addr show usb0 || true
echo === PORTS ===
ss -ltn | grep -E ":8000|:8011|:8012|:8014" || true
