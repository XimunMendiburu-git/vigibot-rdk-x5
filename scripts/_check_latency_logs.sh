#!/usr/bin/env bash
grep -E 'LATENCY|alert|YOLO|AIRBOT ready|seek start|mouth_flag|first_|Gemini|attente|pipeline|stereo' /tmp/cup_stereo_distance.log 2>/dev/null | tail -80
echo '--- status ---'
python3 - <<'PY'
import json
try:
    print(json.dumps(json.load(open('/tmp/cup_seek_status.json')), indent=2)[:1200])
except Exception as e:
    print('no status', e)
PY
echo '--- procs ---'
pgrep -af 'cup_stereo_distance|mouth_open|gemini_bridge|orbbec|camera_container' | grep -v pgrep | head -20
