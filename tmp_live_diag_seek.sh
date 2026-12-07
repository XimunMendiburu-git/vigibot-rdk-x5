#!/usr/bin/env bash
set -u
echo '===8011==='
curl -s --max-time 2 http://127.0.0.1:8011/status || echo FAIL_8011
echo
echo '===8012==='
curl -s -o /dev/null -w 'http=%{http_code}\n' --max-time 2 http://127.0.0.1:8012/ || echo FAIL_8012
echo '===cup_status==='
cat /tmp/cup_seek_status.json 2>/dev/null || echo NO_STATUS
echo
echo '===flags==='
for f in /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/airbot_estop.flag /tmp/ui_armed.flag /tmp/cup_ui_armed.flag /tmp/mouth_handoff.flag; do
  if [[ -f "$f" ]]; then
    echo -n "$f: "
    cat "$f"
  else
    echo "$f: missing"
  fi
done
echo '===procs==='
pgrep -af 'cup_stereo_distance|mouth_open_alert|yolo|ultralytics|face_bpu|resume_face' | grep -v 'pgrep' || true
echo '===ports==='
ss -ltn | grep -E ':8011|:8012|:8000' || true
echo '===cup_log_tail==='
tail -n 80 /tmp/cup_stereo_distance.log 2>/dev/null || echo NO_CUP_LOG
echo '===mouth_log_tail==='
tail -n 60 /tmp/mouth_open_alert.log 2>/dev/null || echo NO_MOUTH_LOG
echo '===grep_stuck==='
grep -E 'waiting mouth|not armed|idle|HANDOFF|handoff|lease|YOLO|alert|PHASE|armed|mouth' /tmp/cup_stereo_distance.log 2>/dev/null | tail -40 || true
grep -E 'open>=|hold=|ready|freeze|alert|handoff|armed' /tmp/mouth_open_alert.log 2>/dev/null | tail -30 || true
