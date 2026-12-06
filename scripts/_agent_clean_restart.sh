#!/bin/bash
# One-shot clean Relancer: break stuck flock (children inherited FD9), hard-kill, then ui_restart.
set +e
export HOME=/home/sunrise
LOG=/tmp/agent_clean_restart.log
exec >"$LOG" 2>&1
echo "==== $(date -Iseconds) agent clean restart BEGIN ===="

echo "=== [0] usb0 before ==="
ip -br addr show usb0 || true

echo "=== [1] hard-kill camera / face / mouth / cup (release stuck Relancer flock) ==="
kill_pidfile() {
  local f="$1"
  if [ -f "$f" ]; then
    local p
    p="$(cat "$f" 2>/dev/null)"
    [ -n "$p" ] && kill -9 "$p" 2>/dev/null || true
    rm -f "$f"
  fi
}
hard_kill_pat() {
  local pat="$1"
  pgrep -af "$pat" 2>/dev/null | while read -r line; do
    local p="${line%% *}"
    [ -z "$p" ] && continue
    case "$line" in
      *agent_clean_restart*|ui_restart_pipeline.sh*) continue ;;
    esac
    echo "  kill -9 $p  ($pat)"
    kill -9 "$p" 2>/dev/null || true
  done
}

kill_pidfile /tmp/cup_stereo_distance.pid
kill_pidfile /tmp/mouth_open_alert.pid
kill_pidfile /tmp/gemini_bridge_960.pid
kill_pidfile /tmp/face_gemini_pipeline.pid
kill_pidfile /tmp/hobot_codec_decode.pid
kill_pidfile /tmp/mono2d_watchdog.pid
kill_pidfile /tmp/mono2d_body.pid
kill_pidfile /tmp/face_landmarks_det.pid
kill_pidfile /tmp/face_landmarks_launch.pid
kill_pidfile /tmp/cup_stereo_pipeline.pgid

for pat in \
  'gemini_bridge_960.py' \
  'face_gemini_pipeline.py' \
  'gemini_to_hbmem.py' \
  'yolo_face_roi_pub.py' \
  'mono2d_watchdog' \
  'body_det_face_landmarks' \
  '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' \
  '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' \
  'hobot_codec_republish' \
  'hobot_image_pub' \
  '/opt/tros/humble/lib/websocket/websocket' \
  'ros2 launch face_landmarks_detection' \
  'ros2 launch websocket' \
  'ros2 launch hobot_codec' \
  'ros2 run face_landmarks_detection' \
  'ros2 run mono2d_body_detection' \
  'cup_stereo_distance.py' \
  '/home/sunrise/mouth_open_alert.py' \
  '/opt/tros/humble/lib/mipi_cam/mipi_cam' \
  'mipi_cam_dual' \
  'stereonet_model_node' \
  'start_stereo_cup_pipeline' \
  'start_face_landmarks.sh' \
  'ros2 launch mipi_cam' \
  'ros2 launch hobot_stereonet' \
  'ros2 launch orbbec_camera' \
  'start_gemini_cup_pipeline' \
  'gemini_330_series' \
  'component_container.*camera_container' \
  'orbbec_camera' \
  'ffmpeg.*video[0-9]' \
  'vigi-encode-gemini' \
  './sbin/nginx -p'
do
  hard_kill_pat "$pat"
done

fuser -k 8000/tcp 8011/tcp 8012/tcp 2>/dev/null || true
rm -f /tmp/cup_seek_active.flag /tmp/cup_stereo_pipeline.lock \
  /tmp/cup_stereo_pipeline.pgid /tmp/cup_seek_status.json \
  /tmp/mouth_open_alert.flag /tmp/face_bpu_pause.flag \
  /tmp/face_landmarks_launch.pid /tmp/ui_restart_pipeline.lock
rm -f /dev/shm/fastrtps_* /dev/shm/sem.fastrtps* /dev/shm/fast_datasharing_* 2>/dev/null || true
sleep 3

echo "=== remaining after kill ==="
pgrep -af 'gemini_bridge|orbbec_camera|camera_container|cup_stereo|mouth_open|face_landmarks_detection|mipi_cam|hobot_codec' \
  | grep -v agent_clean_restart | grep -v 'pgrep -af' || echo "(none)"

echo "=== [2] run ui_restart_pipeline (Gemini face + mouth + cup + :8014) ==="
# Close any inherited flock FD; run pipeline in foreground so we wait for done.
bash /home/sunrise/ui_restart_pipeline.sh
RC=$?
echo "ui_restart_pipeline rc=$RC"

echo "=== [3] ensure cup via start_cup_seek (PUSH=0.39 CAM_SX=-1 YOLO warm) ==="
# Face gemini may have started cup without full env — prefer start_cup_seek settings.
if [ -f /tmp/cup_stereo_distance.pid ]; then
  old=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
  [ -n "$old" ] && kill -9 "$old" 2>/dev/null || true
  rm -f /tmp/cup_stereo_distance.pid
fi
hard_kill_pat 'cup_stereo_distance.py'
fuser -k 8012/tcp 2>/dev/null || true
sleep 1
export AIRBOT_GRASP_Z_M=0.25
export AIRBOT_GRASP_PUSH_M=0.39
export AIRBOT_GRASP_RETREAT_M=0.39
export AIRBOT_GRASP_LIFT_M=0.05
export AIRBOT_CAM_SX=-1.0
export CUP_KEEP_YOLO_WARM=1
export CUP_PRELOAD_YOLO=1
bash /home/sunrise/start_cup_seek.sh
sleep 3

echo "=== [4] ensure :8014 ==="
if ! curl -sS --max-time 2 -o /dev/null -w '%{http_code}' http://127.0.0.1:8014/ | grep -qE '200|401|403'; then
  if [ -x /home/sunrise/start_airbot_manual_ui.sh ]; then
    bash /home/sunrise/start_airbot_manual_ui.sh
    sleep 2
  fi
fi

echo "=== [5] verify ==="
echo "usb0: $(ip -br addr show usb0 2>/dev/null || echo missing)"
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
F8000=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8000/TogetheROS/ || echo 000)
F8011=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8011/ || echo 000)
F8012=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8012/ || echo 000)
F8014=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8014/ || echo 000)
echo "HTTP face=$F8000 mouth=$F8011 cup=$F8012 ui=$F8014"
curl -sS --max-time 2 http://127.0.0.1:8011/status 2>/dev/null | head -c 400; echo

PID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
if [ -n "$PID" ] && [ -d "/proc/$PID" ]; then
  echo "=== cup env ==="
  tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_Z_M|AIRBOT_GRASP_PUSH_M|AIRBOT_GRASP_RETREAT_M|AIRBOT_GRASP_LIFT_M|AIRBOT_CAM_SX|CUP_KEEP_YOLO|AIRBOT_APPROACH_GATE' | sort
fi

echo "==== $(date -Iseconds) agent clean restart END ===="
echo "READY face=$F8000 mouth=$F8011 cup=$F8012 ui=$F8014"
