#!/bin/bash
set +e
export HOME=/home/sunrise
cd /home/sunrise

echo "==== $(date -Iseconds) stabilize idle ===="

# 1) Yield best-effort + hard stop mouth/cup motion cycle
curl -s -m 1 -X POST http://127.0.0.1:8014/api/yield -H 'Content-Type: application/json' -d '{}' >/dev/null 2>&1 || true

for f in /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid /tmp/airbot_manual_ui.pid; do
  if [ -f "$f" ]; then kill -9 "$(cat "$f")" 2>/dev/null || true; rm -f "$f"; fi
done
pkill -9 -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
pkill -9 -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
pkill -9 -f 'airbot_manual_ui.py' 2>/dev/null || true
fuser -k 8011/tcp 8012/tcp 8014/tcp 2>/dev/null || true

rm -f /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag \
  /tmp/mouth_handoff.flag /tmp/cup_seek_status.json 2>/dev/null || true
sleep 1

# 2) Deduplicate face stack — keep newest gemini_bridge only
BRIDGES=$(pgrep -f 'python3 /home/sunrise/gemini_bridge_960.py' | sort -n)
COUNT=$(echo "$BRIDGES" | grep -c . || true)
echo "gemini_bridge count=$COUNT -> $BRIDGES"
if [ "$COUNT" -gt 1 ]; then
  KEEP=$(echo "$BRIDGES" | tail -1)
  for p in $BRIDGES; do
    if [ "$p" != "$KEEP" ]; then
      echo "kill duplicate bridge $p"
      kill -9 "$p" 2>/dev/null || true
    fi
  done
fi

# Dedup mono2d / face_landmarks / hobot_codec / websocket — keep newest of each
dedup_pat() {
  local pat="$1"
  local pids
  pids=$(pgrep -f "$pat" | sort -n)
  local n
  n=$(echo "$pids" | grep -c . || true)
  if [ "$n" -gt 1 ]; then
    local keep
    keep=$(echo "$pids" | tail -1)
    for p in $pids; do
      [ "$p" = "$keep" ] && continue
      echo "dedup kill $p ($pat)"
      kill -9 "$p" 2>/dev/null || true
    done
  fi
}
dedup_pat '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection'
dedup_pat '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection'
dedup_pat '/opt/tros/humble/lib/hobot_codec/hobot_codec_republish'
dedup_pat '/opt/tros/humble/lib/websocket/websocket'
# Also python wrappers for ros2 run duplicates of bridge parent trees — leave orbbec alone

echo "orbbec:"
pgrep -af 'orbbec_camera gemini|camera_container' | grep -v pgrep | head -5 || echo MISSING

# 3) Ensure :8000 up; if not, start face once
if ! ss -ltn | grep -q ':8000'; then
  echo "face :8000 missing — start_face_landmarks_gemini"
  # Prevent face script from launching cup if env supported — kill after if it does
  export FACE_BRIDGE_FPS=5 FACE_JPEG_QUALITY=45 FACE_COLOR_COMPRESSED=0 FACE_IS_SYNC_MODE=1
  export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
  export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  bash /home/sunrise/start_face_landmarks_gemini.sh
  sleep 6
  # Face script often starts mouth+cup — stop them so we control env
  pkill -9 -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
  pkill -9 -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
  fuser -k 8011/tcp 8012/tcp 2>/dev/null || true
  rm -f /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid \
    /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag
  sleep 1
else
  echo "face :8000 OK — resume BPU"
  if [ -x /home/sunrise/resume_face_bpu.sh ]; then
    bash /home/sunrise/resume_face_bpu.sh >/tmp/resume_face_idle.log 2>&1 || true
  fi
  rm -f /tmp/face_bpu_pause.flag
fi

# Overlay
if [ -x /home/sunrise/inject_mouth_overlay.sh ]; then
  echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi

# 4) Start mouth then cup then UI (controlled)
bash /home/sunrise/start_mouth_open_alert.sh
sleep 1
export AIRBOT_GRASP_PUSH_M=0.35
export AIRBOT_GRASP_RETREAT_M=0.35
export AIRBOT_FACE_OFFER_DIST_M=0.10
bash /home/sunrise/start_cup_seek.sh
sleep 2
bash /home/sunrise/start_airbot_manual_ui.sh
sleep 3

# If mouth immediately alerted (stuck/spurious), clear and nudge idle without killing face
ST=$(curl -s --max-time 2 http://127.0.0.1:8011/status 2>/dev/null)
echo "status_after_start=$ST"
if echo "$ST" | grep -q '"alert": true'; then
  echo "spurious/stuck alert — reset mouth+cup to idle"
  kill -9 "$(cat /tmp/mouth_open_alert.pid 2>/dev/null)" 2>/dev/null || true
  kill -9 "$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)" 2>/dev/null || true
  pkill -9 -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
  pkill -9 -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
  fuser -k 8011/tcp 8012/tcp 2>/dev/null || true
  rm -f /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag \
    /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid
  sleep 1
  if [ -x /home/sunrise/resume_face_bpu.sh ]; then
    bash /home/sunrise/resume_face_bpu.sh >/tmp/resume_face_idle2.log 2>&1 || true
  fi
  bash /home/sunrise/start_mouth_open_alert.sh
  sleep 1
  export AIRBOT_GRASP_PUSH_M=0.35 AIRBOT_GRASP_RETREAT_M=0.35 AIRBOT_FACE_OFFER_DIST_M=0.10
  bash /home/sunrise/start_cup_seek.sh
  sleep 2
fi

# Ensure UI still up (cup may have taken lease)
if ! ss -ltn | grep -q ':8014'; then
  bash /home/sunrise/start_airbot_manual_ui.sh
  sleep 2
fi

echo "=== VERIFY ==="
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
for p in 8000 8011 8012 8014; do
  c=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 3 "http://127.0.0.1:${p}/")
  echo "HTTP :$p -> $c"
done
echo "MOUTH:"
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
CPID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
if [ -n "$CPID" ] && [ -r /proc/$CPID/environ ]; then
  echo "CUP_ENV:"; tr '\0' '\n' < /proc/$CPID/environ | grep -E 'AIRBOT_GRASP_PUSH_M|AIRBOT_FACE_OFFER_DIST_M' | sort
fi
echo "PROCS:"
pgrep -af 'mouth_open_alert.py|cup_stereo_distance.py|airbot_manual_ui.py|gemini_bridge_960.py|orbbec_camera|camera_container|face_landmarks_detection|mono2d_body_detection|nginx' \
  | grep -v 'pgrep -af' | head -40
echo "==== done ===="
