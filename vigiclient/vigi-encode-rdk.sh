#!/usr/bin/env bash
# Video source 0 — native C++ libx264 encoder.
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}
export VIGI_HW_ENCODE=0

BIN=/usr/local/vigiclient/vigi-encode-x264
if [[ ! -x "$BIN" ]]; then
  echo "missing $BIN — build with rebuild-x264-on-board.sh" >&2
  exit 1
fi

pid=""
cleanup() {
  if [[ -n "${pid}" ]]; then
    kill "${pid}" 2>/dev/null || true
    wait "${pid}" 2>/dev/null || true
  fi
  exit 0
}
trap cleanup TERM INT

sleep 2
while true; do
  if pgrep -f '/usr/local/vigiclient/vigi-encode-x264 ' >/dev/null; then
    echo "x264 encoder already running" >&2
    sleep 3
    continue
  fi
  "$BIN" "$@" &
  pid=$!
  wait "${pid}"
  pid=""
  echo "x264 encoder exited, retry in 3s" >&2
  sleep 3
done
