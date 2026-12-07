#!/bin/bash
set +e
export HOME=/home/sunrise
cd /home/sunrise

echo "==== $(date -Iseconds) finish restart ===="
echo "=== CURRENT ==="
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || echo 'no ports'
pgrep -af 'mouth_open_alert|cup_stereo_distance|gemini_bridge|face_landmarks|mono2d_body|orbbec_camera|camera_container|airbot_manual|websocket|nginx' \
  | grep -v 'pgrep -af' | head -50

# If face start killed mouth/cup via its internal cup start, ensure clean set
rm -f /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag 2>/dev/null || true

# Ensure face HTTP :8000
if ! ss -ltn | grep -q ':8000'; then
  echo "=== :8000 down — restart face gemini ==="
  export FACE_BRIDGE_FPS=5 FACE_JPEG_QUALITY=45 FACE_COLOR_COMPRESSED=0 FACE_IS_SYNC_MODE=1
  export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
  export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  # Avoid face script also restarting cup if possible — but script does sequential.
  # Kill stale mouth/cup first so face script can start clean ones.
  pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
  pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
  fuser -k 8011/tcp 8012/tcp 2>/dev/null || true
  bash /home/sunrise/start_face_landmarks_gemini.sh
  sleep 8
  if [ -x /home/sunrise/inject_mouth_overlay.sh ]; then
    echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
  fi
fi

# Mouth
if ! kill -0 "$(cat /tmp/mouth_open_alert.pid 2>/dev/null)" 2>/dev/null; then
  echo "=== start mouth ==="
  pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
  rm -f /tmp/mouth_open_alert.pid
  bash /home/sunrise/start_mouth_open_alert.sh
  sleep 1
else
  echo "mouth already pid=$(cat /tmp/mouth_open_alert.pid)"
fi

# Cup with required params (restart if wrong or dead)
NEED_CUP=0
if ! kill -0 "$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)" 2>/dev/null; then
  NEED_CUP=1
fi
if [ "$NEED_CUP" = "1" ]; then
  echo "=== start cup PUSH=0.35 offer=0.10 ==="
  pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
  rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag
  sleep 0.5
  export AIRBOT_GRASP_PUSH_M=0.35
  export AIRBOT_GRASP_RETREAT_M=0.35
  export AIRBOT_FACE_OFFER_DIST_M=0.10
  bash /home/sunrise/start_cup_seek.sh
  sleep 2
else
  echo "cup already pid=$(cat /tmp/cup_stereo_distance.pid)"
  # Force restart to ensure PUSH/offer env
  pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
  rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag
  sleep 0.5
  export AIRBOT_GRASP_PUSH_M=0.35
  export AIRBOT_GRASP_RETREAT_M=0.35
  export AIRBOT_FACE_OFFER_DIST_M=0.10
  bash /home/sunrise/start_cup_seek.sh
  sleep 2
fi

# UI
if ! kill -0 "$(cat /tmp/airbot_manual_ui.pid 2>/dev/null)" 2>/dev/null || ! ss -ltn | grep -q ':8014'; then
  echo "=== start UI ==="
  bash /home/sunrise/start_airbot_manual_ui.sh
  sleep 2
fi

# Clear pause again (cup start may set then clear)
rm -f /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag 2>/dev/null || true
if [ -x /home/sunrise/resume_face_bpu.sh ]; then
  bash /home/sunrise/resume_face_bpu.sh >/tmp/resume_face_finish.log 2>&1 || true
fi
sleep 5

echo "=== FINAL VERIFY ==="
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
for p in 8000 8011 8012 8014; do
  c=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 3 "http://127.0.0.1:${p}/")
  echo "HTTP :$p -> $c"
done
echo "MOUTH_STATUS:"
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
echo "FLAGS:"
for f in /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag; do
  [ -e "$f" ] && ls -la "$f" || echo "absent $f"
done
echo "PIDS:"
for f in /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid /tmp/airbot_manual_ui.pid /tmp/gemini_bridge_960.pid /tmp/cup_stereo_pipeline.pgid; do
  if [ -f "$f" ]; then
    p=$(cat "$f"); a=no; kill -0 "$p" 2>/dev/null && a=yes
    echo "  $f=$p alive=$a"
  else
    echo "  absent $f"
  fi
done
# cup env check
CPID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
if [ -n "$CPID" ] && [ -r /proc/$CPID/environ ]; then
  echo "CUP_ENV:"
  tr '\0' '\n' < /proc/$CPID/environ | grep -E 'AIRBOT_GRASP_PUSH_M|AIRBOT_FACE_OFFER_DIST_M' | sort
fi
echo "PROCS:"
pgrep -af 'mouth_open_alert.py|cup_stereo_distance.py|airbot_manual_ui.py|gemini_bridge_960|orbbec_camera|camera_container|face_landmarks_detection|mono2d_body|nginx' \
  | grep -v 'pgrep -af' | head -40
echo "==== done ===="
