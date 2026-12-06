#!/usr/bin/env bash
set +e
# Kill by exact python/bin paths to avoid matching this script's cmdline.
kill_pat() {
  local re="$1"
  local pids
  pids=$(pgrep -f "$re" 2>/dev/null || true)
  for pid in $pids; do
    # skip self
    if [[ "$pid" -eq "$$" ]]; then continue; fi
    kill "$pid" 2>/dev/null || true
  done
}
kill_pat 'body_det_face_landmarks'
kill_pat '/home/sunrise/face_gemini_pipeline.py'
kill_pat '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection'
kill_pat '/opt/tros/humble/lib/websocket/websocket'
kill_pat 'ros2 run face_landmarks_detection'
kill_pat 'ros2 launch face_landmarks_detection'
kill_pat 'ros2 launch websocket'
fuser -k 8000/tcp 2>/dev/null || true
sleep 2
echo ' surviving:'
pgrep -af 'face_gemini|face_landmarks|websocket.launch|body_det_face' || echo none
