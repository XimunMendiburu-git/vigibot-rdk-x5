#!/usr/bin/env bash
set -euo pipefail
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "cup_pid=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_PUSH_M|AIRBOT_GRASP_RETREAT_M|AIRBOT_GRASP_PUSH_MAX_M|AIRBOT_GRASP_Z_M' | sort
echo "--- startup ---"
grep -aE 'started cup_seek|grasp_z=' /tmp/cup_stereo_distance.log | tail -5
echo "--- prior grasps (pre-restart) ---"
grep -aE 'adaptive push=|enter grasp sequence' /tmp/cup_stereo_distance.log | tail -10
echo "--- pgrep ---"
pgrep -af cup_stereo_distance || true
