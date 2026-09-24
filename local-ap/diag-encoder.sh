#!/usr/bin/env bash
set -u
echo '=== ENCODERS ==='
pgrep -a vigi-encode || echo NONE
echo '=== WRAPPERS ==='
pgrep -af 'vigi-encode-.*\.sh' || echo NONE
echo '=== LISTEN ==='
ss -ltn | grep -E '8043|8044|8045|8050|80 ' || true
echo '=== SYS CMDDIFFUSION ==='
python3 - <<'PY'
import json
d=json.load(open("/usr/local/vigiclient/sys.json"))
print("CMDDIFFUSION", d.get("CMDDIFFUSION"))
print("VIDEOLOCALPORT", d.get("VIDEOLOCALPORT"))
PY
echo '=== BINS ==='
ls -l --time-style=long-iso /usr/local/vigiclient/vigi-encode-x264 /usr/local/vigiclient/vigi-encode-pose /usr/local/vigiclient/vigi-encode-yolo /usr/local/vigiclient/vigi-encode-rdk.sh 2>/dev/null
echo '=== JOURNAL vigiclient ==='
journalctl -u vigiclient -n 200 --no-pager
echo '=== PORTAL LOG ==='
journalctl -u vigi-portal -n 80 --no-pager
echo '=== encoder fds ==='
for p in $(pgrep -x vigi-encode-pose; pgrep -x vigi-encode-x264; pgrep -x vigi-encode-yolo); do
  echo "-- pid $p $(tr '\0' ' ' < /proc/$p/cmdline)"
  ls -l /proc/$p/fd 2>/dev/null | head -30
done
echo '=== video nodes ==='
ls -l /dev/video* 2>/dev/null || true
echo '=== i2c cameras ==='
i2cdetect -y 6 2>/dev/null | head -20 || true
