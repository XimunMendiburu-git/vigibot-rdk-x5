#!/bin/bash
set +e
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:$p/")
  echo ":$p -> $code"
done
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
# If mouth stuck in HANDOFF while cup idle, clear latch
st=$(curl -s --max-time 2 http://127.0.0.1:8011/status)
echo "$st" | grep -q 'HANDOFF' && echo "$st" | grep -q '"cup_phase": "idle"' && {
  echo "clear stuck HANDOFF"
  rm -f /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag
  set +u; source /opt/ros/humble/setup.bash; source /opt/tros/humble/setup.bash; set -u
  export RMW_IMPLEMENTATION=rmw_fastrtps_cpp FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml RMW_FASTRTPS_USE_QOS_FROM_XML=1
  pkill -9 -f mouth_open_alert.py 2>/dev/null || true
  fuser -k 8011/tcp 2>/dev/null || true
  sleep 1
  nohup python3 -u /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
  echo $! >/tmp/mouth_open_alert.pid
  sleep 3
  curl -s --max-time 2 http://127.0.0.1:8011/status; echo
}
pgrep -af 'gemini_bridge_960|mouth_open_alert|cup_stereo_distance|airbot_manual_ui' | grep -v pgrep | head -8
