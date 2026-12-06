cd /home/sunrise
for f in _start_mouth_grab.sh start_cup_seek.sh; do tr -d "\r" < "$f" > "/tmp/$f" && mv "/tmp/$f" "$f" && chmod +x "$f"; done
bash /home/sunrise/_start_mouth_grab.sh
sleep 2
echo === AFTER START ===
cat /tmp/cup_seek_status.json
echo
pgrep -af cup_stereo_distance.py
pgrep -af airbot_manual_ui.py || echo manual_ui_down
rm -f /tmp/airbot_estop.flag /tmp/mouth_open_alert.flag
sleep 1
printf "%s\n" "{\"src\":\"verify_grab_lease\",\"ts\":$(date +%s)}" > /tmp/mouth_open_alert.flag
sleep 10
echo === AFTER TRIGGER ===
cat /tmp/cup_seek_status.json
echo
tail -80 /tmp/cup_stereo_distance.log
echo === PORTS USB0 ===
ss -ltn | grep 8000; ss -ltn | grep 8011; ss -ltn | grep 8012; ss -ltn | grep 8014 || echo no_8014
ip -br addr show usb0
