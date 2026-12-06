#!/bin/bash
set +e
pgrep -af 'stereonet_model|mipi_cam_dual|start_stereo_cup_pipeline' | awk '{print $1}' | while read -r p; do
  kill -9 "$p" 2>/dev/null || true
done
rm -f /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid /tmp/cup_seek_active.flag
sleep 1
if ! pgrep -f 'face_landmarks_detection' >/dev/null; then
  bash /home/sunrise/start_face_landmarks.sh
  sleep 5
fi
echo "=== left ==="
pgrep -af 'stereonet|mipi_cam_dual' || echo "no stereonet"
pgrep -af 'face_landmarks_detection|mipi_cam --ros' | head -6
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
echo "=== install ==="
tail -n 6 /tmp/install_orbbec_gemini.log
