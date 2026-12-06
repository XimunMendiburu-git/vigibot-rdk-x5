#!/usr/bin/env bash
set +e
ps -ef | grep -E 'orbbec_camera|cup_stereo_distance|component_container' | grep -v grep
echo '--- status ---'
cat /tmp/cup_seek_status.json
echo
echo '--- mjpeg ---'
curl --max-time 3 -s http://127.0.0.1:8012/stream.mjpg -o /tmp/mjpeg_sample.bin
ls -la /tmp/mjpeg_sample.bin
file /tmp/mjpeg_sample.bin 2>/dev/null || true
# show jpeg markers count
python3 - <<'PY'
from pathlib import Path
b = Path('/tmp/mjpeg_sample.bin').read_bytes()
print('bytes', len(b), 'soi', b.count(b'\xff\xd8'), 'eoi', b.count(b'\xff\xd9'))
print('head', b[:20])
PY
echo '--- html ---'
curl --max-time 2 -s http://127.0.0.1:8012/ | head -c 400
echo
