#!/bin/bash
# Full pipeline restart from UI button (Face Landmarks + mouth + cup YOLO).
# Invoked async by mouth_open_alert HTTP /restart — safe against pkill self-match.
set +e
LOG=/tmp/ui_restart_pipeline.log
exec >>"$LOG" 2>&1
echo "==== $(date -Iseconds) UI restart begin ===="

# Delay so HTTP /restart can answer the browser first.
sleep 1

kill_pidfile() {
  local f="$1"
  if [ -f "$f" ]; then
    kill "$(cat "$f")" 2>/dev/null || true
    rm -f "$f"
  fi
}

# Stop cup / mouth via pidfiles (preferred)
kill_pidfile /tmp/cup_stereo_distance.pid
kill_pidfile /tmp/mouth_open_alert.pid

# Stop Gemini / leftover MIPI stereonet (not Face Landmarks yet)
pgrep -af 'orbbec_camera|gemini_330|start_gemini_cup_pipeline' \
  | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af 'stereonet_model_node|mipi_cam_dual_channel|start_stereo_cup_pipeline' \
  | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
# Face landmarks stack (will restart below)
pgrep -af 'face_landmarks_detection|mono2d_body_detection|hobot_codec_republish' \
  | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af '/opt/tros/humble/lib/websocket/websocket' \
  | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af 'ros2 launch face_landmarks_detection|ros2 launch mipi_cam|ros2 launch hobot_stereonet|ros2 launch orbbec_camera' \
  | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af 'sbin/nginx -p' | awk '{print $1}' | while read -r p; do kill "$p" 2>/dev/null || true; done
pgrep -af '/opt/tros/humble/lib/mipi_cam/mipi_cam' \
  | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done

rm -f /tmp/cup_seek_active.flag /tmp/cup_stereo_pipeline.lock \
  /tmp/cup_stereo_pipeline.pgid /tmp/cup_seek_status.json \
  /tmp/mouth_open_alert.flag /tmp/face_landmarks_launch.pid
sleep 2

echo "=== start face landmarks ==="
bash /home/sunrise/start_face_landmarks.sh
sleep 5

echo "=== start mouth + cup ==="
export CUP_FORCE_DEMO=0
export CUP_ALLOW_DEMO_FALLBACK=0
bash /home/sunrise/start_mouth_open_alert.sh
if [ -x /home/sunrise/inject_mouth_overlay.sh ]; then
  bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi
bash /home/sunrise/start_cup_seek.sh
sleep 3

echo "=== verify ==="
ss -ltn | grep -E ':8000|:8011|:8012' || true
pgrep -af 'python3 /home/sunrise/(mouth_open_alert|cup_stereo_distance)|face_landmarks_detection|mipi_cam' | head -20 || true
curl -sS --max-time 2 http://127.0.0.1:8011/status || echo "status not up yet"
echo
echo "==== $(date -Iseconds) UI restart done ===="
