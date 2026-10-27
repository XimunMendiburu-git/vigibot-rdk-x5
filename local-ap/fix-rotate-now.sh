#!/usr/bin/env bash
# Kill duplicate encoders; keep a single stream with Vigibot ROTATE.
set -u
ROTATE="${1:-180}"
SOURCE="${2:-pose}" # pose|yolo|x264

while read -r pid cmd; do
  case "$cmd" in
    *fix-rotate-now*) ;;
    *vigi-encode*|*vigi-boot-video*)
      kill -9 "$pid" 2>/dev/null || true
      ;;
  esac
done < <(ps -eo pid=,args=)
rm -f /tmp/vigi-stereo.lock
sleep 2

export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}
export VIGI_PORT=8043 VIGI_TAP_PORT=8050 VIGI_ROTATE="$ROTATE"

case "$SOURCE" in
  yolo)
    nohup /usr/local/vigiclient/vigi-encode-yolo.sh 640 480 15 1500000 "$ROTATE" \
      >/tmp/vigi-enc.log 2>&1 &
    ;;
  x264|rdk)
    nohup /usr/local/vigiclient/vigi-encode-rdk.sh 640 480 15 1500000 "$ROTATE" \
      >/tmp/vigi-enc.log 2>&1 &
    ;;
  *)
    nohup /usr/local/vigiclient/vigi-encode-pose.sh 640 480 15 1500000 "$ROTATE" \
      >/tmp/vigi-enc.log 2>&1 &
    ;;
esac

sleep 5
echo "=== procs ==="
pgrep -af '/usr/local/vigiclient/vigi-encode' | grep -v pgrep || echo NONE
echo "=== log ==="
tail -25 /tmp/vigi-enc.log
