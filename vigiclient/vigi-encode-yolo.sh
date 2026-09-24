#!/usr/bin/env bash
# Video source 1 — YOLO overlay (full C++).
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}

BIN=/usr/local/vigiclient/vigi-encode-yolo
if [[ ! -x "$BIN" ]]; then
  echo "missing $BIN — build with rebuild-yolo-cpp-on-board.sh" >&2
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
  if pgrep -f '/usr/local/vigiclient/vigi-encode-yolo ' >/dev/null; then
    echo "yolo encoder already running" >&2
    sleep 3
    continue
  fi
  "$BIN" "$@" &
  pid=$!
  wait "${pid}"
  pid=""
  echo "yolo encoder exited, retry in 3s" >&2
  sleep 3
done
