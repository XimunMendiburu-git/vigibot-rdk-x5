#!/bin/bash
set +e
export HOME=/home/sunrise
cd /home/sunrise

echo "==== $(date -Iseconds) reface keep orbbec ===="
# Keep Orbbec; restart face gemini stack only
for f in /tmp/gemini_bridge_960.pid /tmp/face_gemini_pipeline.pid /tmp/hobot_codec_decode.pid \
         /tmp/mono2d_watchdog.pid /tmp/mono2d_body.pid /tmp/face_landmarks_det.pid \
         /tmp/face_landmarks_launch.pid; do
  if [ -f "$f" ]; then
    p=$(cat "$f" 2>/dev/null)
    kill -9 "$p" 2>/dev/null || true
    rm -f "$f"
  fi
done
pkill -f 'gemini_bridge_960.py' 2>/dev/null || true
pkill -f 'face_gemini_pipeline.py' 2>/dev/null || true
pkill -f 'face_landmarks_detection' 2>/dev/null || true
pkill -f 'mono2d_body_detection' 2>/dev/null || true
pkill -f 'hobot_codec_republish' 2>/dev/null || true
pkill -f 'hobot_codec_decode' 2>/dev/null || true
# Keep :8000 nginx/websocket if possible; face start will bring back
pkill -f '/opt/tros/humble/lib/websocket/websocket' 2>/dev/null || true
fuser -k 8000/tcp 2>/dev/null || true
rm -f /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag 2>/dev/null || true
sleep 2

echo "orbbec check:"
pgrep -af 'orbbec_camera|camera_container' | grep -v pgrep | head -5 || echo MISSING

export FACE_BRIDGE_FPS=5
export FACE_JPEG_QUALITY=45
export FACE_COLOR_COMPRESSED=0
export FACE_IS_SYNC_MODE=1
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

bash /home/sunrise/start_face_landmarks_gemini.sh
sleep 10

if [ -x /home/sunrise/inject_mouth_overlay.sh ]; then
  echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi

# mouth/cup may still be up; verify + restart mouth if dead
if ! kill -0 "$(cat /tmp/mouth_open_alert.pid 2>/dev/null)" 2>/dev/null; then
  bash /home/sunrise/start_mouth_open_alert.sh
fi
if ! kill -0 "$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)" 2>/dev/null; then
  export AIRBOT_GRASP_PUSH_M=0.35
  export AIRBOT_GRASP_RETREAT_M=0.35
  export AIRBOT_FACE_OFFER_DIST_M=0.10
  bash /home/sunrise/start_cup_seek.sh
fi
if ! kill -0 "$(cat /tmp/airbot_manual_ui.pid 2>/dev/null)" 2>/dev/null; then
  bash /home/sunrise/start_airbot_manual_ui.sh
fi

sleep 4
echo "=== VERIFY ==="
for p in 8000 8011 8012 8014; do
  c=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 3 "http://127.0.0.1:${p}/")
  echo ":$p -> $c"
done
echo "MOUTH:"
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
echo "PIDS:"
for f in /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid /tmp/airbot_manual_ui.pid /tmp/gemini_bridge_960.pid /tmp/cup_stereo_pipeline.pgid; do
  if [ -f "$f" ]; then
    p=$(cat "$f"); a=no; kill -0 "$p" 2>/dev/null && a=yes
    echo "$f=$p alive=$a"
  fi
done
pgrep -af 'mouth_open_alert.py|cup_stereo_distance.py|airbot_manual_ui.py|gemini_bridge_960|orbbec_camera|camera_container|face_landmarks_detection|mono2d_body|nginx' \
  | grep -v 'pgrep -af' | head -40
echo "==== done ===="
