#!/usr/bin/env bash
set -euo pipefail
echo "Waiting for cup idle + face unpaused for keypoints check..."
for i in $(seq 1 120); do
  st=$(curl -s --max-time 1 http://127.0.0.1:8011/status || true)
  phase=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d.get("cup_phase"), d.get("flux_event"), d.get("ratio"))' "$st" 2>/dev/null || echo '?')
  echo "t=$i $phase pause=$(test -f /tmp/face_bpu_pause.flag && echo YES || echo no)"
  if echo "$phase" | grep -q '^idle '; then
    # ensure pause cleared for mouth viewing
    if [[ -f /tmp/face_bpu_pause.flag ]]; then
      echo "idle but pause sticky — clearing"
      rm -f /tmp/face_bpu_pause.flag
    fi
    sleep 4
    break
  fi
  sleep 2
done

echo "=== procs ==="
ps -ef | grep -E 'mono2d_body_detection|face_landmarks_detection|websocket_only' | grep -v grep | grep -v hobot_mono2d || true
ps -ef | grep '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' | grep -v grep || echo 'NO_MONO_BIN'

echo "=== live ratios (mouth phase) ==="
prev=""
changed=0
for i in 1 2 3 4 5 6 7 8; do
  line=$(curl -s --max-time 1 http://127.0.0.1:8011/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get("cup_phase"), d.get("ratio"), d.get("state"), d.get("open"))')
  echo "$line"
  r=$(echo "$line" | awk '{print $2}')
  if [[ -n "$prev" && "$r" != "$prev" ]]; then changed=1; fi
  prev=$r
  sleep 1
done
echo "ratio_changed=$changed"
echo "=== websocket ==="
pgrep -af 'websocket_only_show_image:=False' || true
echo "WAIT_IDLE_DONE"
