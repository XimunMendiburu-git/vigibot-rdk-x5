#!/usr/bin/env bash
set +e
python3 /home/sunrise/_fix_crlf.py >/dev/null
bash /home/sunrise/start_face_landmarks_gemini.sh
# ensure mouth is up
if ! pgrep -f '/home/sunrise/mouth_open_alert.py' >/dev/null; then
  bash -lc 'source /opt/ros/humble/setup.bash; source /opt/tros/humble/setup.bash; nohup python3 /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &'
fi
sleep 5
echo '=== bridge ==='
tail -20 /tmp/gemini_to_hbmem.log
echo '=== face log tail ==='
tail -30 /tmp/face_landmarks_gemini.log
echo '=== hz body ==='
bash -lc 'source /opt/ros/humble/setup.bash; source /opt/tros/humble/setup.bash; timeout 8 ros2 topic hz /hobot_mono2d_body_detection' || true
echo '=== hz landmarks ==='
bash -lc 'source /opt/ros/humble/setup.bash; source /opt/tros/humble/setup.bash; timeout 8 ros2 topic hz /hobot_face_landmarks_detection' || true
echo '=== mouth ==='
curl -s --max-time 2 http://127.0.0.1:8011/status || true
echo
echo '=== sample landmark msg ==='
bash -lc 'source /opt/ros/humble/setup.bash; source /opt/tros/humble/setup.bash; timeout 5 ros2 topic echo /hobot_face_landmarks_detection --once' 2>&1 | head -40 || true
