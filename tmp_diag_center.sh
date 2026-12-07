#!/usr/bin/env bash
set +e
echo "===== CUP STATUS ====="
curl -s --max-time 3 http://127.0.0.1:8012/status 2>/dev/null | head -c 2000; echo
cat /tmp/cup_seek_status.json 2>/dev/null; echo
echo "===== KILL / PHASE HISTORY ====="
grep -nE 'YOLO_FLUX_|center_timeout|approach_timeout|enter CENTER|enter GRASP|GRASP_|re-APPROACH|PHASE_LATENCY|IDLE \(|YOLO seek start|face BPU|YOLO loaded|first_yolo|stereo_Z|height_|Z_out|good_enough|PRISE|FLUX_KILLED' /tmp/cup_stereo_distance.log | tail -200
echo "===== COUNT KILLS ====="
grep -c 'center_timeout' /tmp/cup_stereo_distance.log
grep -c 'approach_timeout' /tmp/cup_stereo_distance.log
grep -c 'YOLO_FLUX_KILLED' /tmp/cup_stereo_distance.log
grep -c 'YOLO seek start' /tmp/cup_stereo_distance.log
grep -c 'GRASP_BLOCKED' /tmp/cup_stereo_distance.log
grep -c 'GRASP_ALLOWED' /tmp/cup_stereo_distance.log
grep -c 'enter GRASP' /tmp/cup_stereo_distance.log
echo "===== ENV approach/center ====="
tr '\0' '\n' < /proc/$(pgrep -n -f cup_stereo_distance.py)/environ 2>/dev/null | grep -E 'CUP_|AIRBOT_|YOLO|FREEZE|TIMEOUT|GRASP|Z_|HEIGHT|CENTER|APPROACH' | sort
echo "===== LAST 30 center-related ====="
grep -E 'CENTER|GRASP_|stereo_Z|height_|re-APPROACH|center_timeout|servo|err_' /tmp/cup_stereo_distance.log | tail -40
echo "===== LIVE TAIL CHECK ====="
date; pgrep -af cup_stereo_distance; free -h | head -2
echo DONE
