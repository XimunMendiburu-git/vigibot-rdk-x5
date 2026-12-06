#!/usr/bin/env bash
echo "=== arm / servo / LATENCY lines ==="
grep -E 'LATENCY|AIRBOT|arm |lease|servo|jog|APPROCHE|approach|ensure_arm|dry_run|ready mode|FOLLOW|GATE|CENTRE|enter |grasp|failed|Error|DEADLINE|RESOURCE' \
  /tmp/cup_stereo_distance.log 2>/dev/null | tail -100
echo "=== last seek start block ==="
grep -n 'YOLO seek start\|LATENCY\|AIRBOT ready\|arm lease\|approach_timeout\|enter CENTER\|enter grasp\|first_jog' \
  /tmp/cup_stereo_distance.log 2>/dev/null | tail -40
echo "=== env cup ==="
PID=$(pgrep -n -f /home/sunrise/cup_stereo_distance.py || true)
echo pid=$PID
if [ -n "$PID" ]; then
  tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_|CUP_|FOLLOW|FREEZE' | sort
fi
echo "=== manual ui ==="
pgrep -af airbot_manual_ui | grep -v pgrep || echo none
curl -sS --max-time 2 http://127.0.0.1:8014/api/status 2>/dev/null | python3 -c "import sys,json; d=json.load(sys.stdin); s=d.get('status',d); print({k:s.get(k) for k in ('connected','armed','freedrive','dry_run','message','last_ok','last_error')})" 2>/dev/null || echo ui_down
