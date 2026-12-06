#!/bin/bash
# Clean recover after poisoned FACE_* (sync=0 / compressed=1) crash.
set +e
export HOME=/home/sunrise
LOG=/tmp/recover_stack_now.log
exec >"$LOG" 2>&1
echo "==== $(date -Iseconds) recover_stack BEGIN ===="

echo "=== [0] yield arm lease ==="
curl -sS --max-time 3 -X POST -H 'Content-Type: application/json' -d '{}' \
  http://127.0.0.1:8014/api/yield -w '\nyield_http=%{http_code}\n' || echo yield_fail
sleep 1

# Pin known-good face env for this shell and all children.
export FACE_BRIDGE_FPS=5
export FACE_JPEG_QUALITY=45
export FACE_COLOR_COMPRESSED=0
export FACE_IS_SYNC_MODE=1
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

rm -f /tmp/face_bpu_pause.flag /tmp/ui_restart_pipeline.lock

echo "=== [1] invoke ui_restart_pipeline (ordered Orbbec→face→mouth→cup→UI) ==="
# Drop any inherited flock; run fresh.
nohup bash /home/sunrise/ui_restart_pipeline.sh >/tmp/ui_restart_pipeline.log 2>&1 &
RPID=$!
echo "ui_restart pid=$RPID"
# Wait up to ~3 min for restart to finish
for i in $(seq 1 36); do
  sleep 5
  if grep -q 'UI restart done' /tmp/ui_restart_pipeline.log 2>/dev/null; then
    echo "restart done at iter=$i"
    break
  fi
  if ! kill -0 "$RPID" 2>/dev/null; then
    echo "ui_restart exited early at iter=$i"
    break
  fi
  echo "waiting restart… $i"
done

echo "=== [2] verify env on live face procs ==="
MPID=$(pgrep -n -f '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' || true)
BPID=$(pgrep -n -f 'gemini_bridge_960.py' || true)
LPID=$(pgrep -n -f '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' || true)
echo "mono2d=$MPID bridge=$BPID landmarks=$LPID"
for p in $MPID $BPID $LPID; do
  echo "--- pid $p ---"
  tr '\0' '\n' < /proc/$p/environ 2>/dev/null | grep -E 'FACE_(BRIDGE_FPS|JPEG|COLOR_COMPRESSED|IS_SYNC)' || true
  ps -o args= -p $p 2>/dev/null | tr ' ' '\n' | grep -E 'is_sync_mode|sync' || true
done

echo "=== [3] HTTP + mouth + bridge log ==="
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 3 "http://127.0.0.1:$p/" 2>/dev/null)
  echo ":$p -> $code"
done
curl -s --max-time 3 http://127.0.0.1:8011/status 2>/dev/null | head -c 500
echo
tail -8 /tmp/gemini_bridge_960.log
echo "--- face landmarks (expect NO perpetual find ai ts fail) ---"
tail -15 /tmp/face_landmarks_gemini.log
echo "--- mono sync line ---"
grep -E 'is_sync_mode|sync=' /tmp/mono2d_body.log | tail -5
ps -o pid,pcpu,args -p $(pgrep -d, -f 'gemini_bridge_960|mouth_open_alert|cup_stereo_distance|airbot_manual_ui|mono2d_body_detection|face_landmarks_detection|camera_container|hobot_codec_republish' | head -1) 2>/dev/null
pgrep -af 'gemini_bridge_960|mouth_open_alert|cup_stereo_distance|airbot_manual_ui|mono2d_body_detection|face_landmarks_detection|orbbec_camera|hobot_codec_republish' | grep -v pgrep | head -20
echo "==== $(date -Iseconds) recover_stack END ===="
