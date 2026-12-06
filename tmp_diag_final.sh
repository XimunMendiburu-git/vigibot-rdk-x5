#!/bin/bash
set +e
echo "==== FINAL $(date -Iseconds) ===="
for p in 8000 8011 8012 8014; do
  echo -n ":$p "; curl -s -o /dev/null -w '%{http_code}\n' --max-time 2 http://127.0.0.1:$p/
done
echo "MOUTH:"; curl -s --max-time 2 http://127.0.0.1:8011/status; echo
echo "CUP_JSON:"; cat /tmp/cup_seek_status.json; echo
echo "UI_armed:"; curl -s --max-time 2 http://127.0.0.1:8014/api/status | python3 -c "import sys,json;d=json.load(sys.stdin)['status'];print('armed',d.get('armed'),'dry_run',d.get('dry_run'),'msg',d.get('message'),'last_ok',d.get('last_ok'))"
echo "FLAGS:"; ls /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag 2>/dev/null || echo none
CP=$(pgrep -n -f cup_stereo_distance.py)
echo "cup_pid=$CP"
tr '\0' '\n' < /proc/$CP/environ 2>/dev/null | grep -E 'CUP_LEFT_MAX_HZ|CUP_INFER_EVERY|CUP_MJPEG|AIRBOT_GRASP_PUSH|CUP_KEEP' | sort
echo "mouth STAGE:"; tail -5 /tmp/mouth_open_alert.log
echo "landmarks fails last40=$(tail -40 /tmp/face_landmarks_gemini.log | grep -c 'find ai ts')"
tail -3 /tmp/face_landmarks_gemini.log | grep -E 'input fps|find ai'
echo "CPU top:"; ps -eo pid,pcpu,args --sort=-pcpu | head -6
uptime
echo "sync:"; pgrep -af 'is_sync_mode:=1' | grep -v pgrep | head -3
echo "PIDs:"; printf 'cam=%s bridge=%s mono=%s lm=%s mouth=%s cup=%s ui=%s\n' \
  "$(pgrep -n -f component_container || echo -)" \
  "$(pgrep -n -f gemini_bridge_960.py || echo -)" \
  "$(pgrep -n -f mono2d_body_detection/mono2d_body_detection || echo -)" \
  "$(pgrep -n -f face_landmarks_detection/face_landmarks_detection || echo -)" \
  "$(pgrep -n -f mouth_open_alert.py || echo -)" \
  "$(pgrep -n -f cup_stereo_distance.py || echo -)" \
  "$(pgrep -n -f airbot_manual_ui.py || echo -)"
