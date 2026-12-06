set -e
cd /home/sunrise
echo === CODE SNIPPET ===
grep -n "follow_only\|YOLO gobelet\|mode=GRAB\|_release_arm\|_grab_limits\|PRISE" /home/sunrise/cup_stereo_distance.py | head -30
echo === CUP LOG TAIL ===
tail -40 /tmp/cup_stereo_distance.log
echo === RESTART MOUTH OVERLAY ===
pkill -f /home/sunrise/mouth_open_alert.py || true
sleep 1
bash /home/sunrise/start_mouth_open_alert.sh
sleep 1
bash /home/sunrise/inject_mouth_overlay.sh || true
echo === VERIFY TRIGGER ===
tr -d "\r" < /home/sunrise/_verify_mouth_grab.sh > /tmp/_verify_mouth_grab.sh && mv /tmp/_verify_mouth_grab.sh /home/sunrise/_verify_mouth_grab.sh && chmod +x /home/sunrise/_verify_mouth_grab.sh
bash /home/sunrise/_verify_mouth_grab.sh
