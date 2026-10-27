#!/usr/bin/env bash
# Video source 2 — body-pose overlay (full C++).
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}

BIN=/usr/local/vigiclient/vigi-encode-pose
if [[ ! -x "$BIN" ]]; then
  echo "missing $BIN — build with rebuild-pose-cpp-on-board.sh" >&2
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

# CSI is often not ready in the first seconds after reboot.
sleep 2
while true; do
  if pgrep -f '/usr/local/vigiclient/vigi-encode-pose ' >/dev/null; then
    echo "pose encoder already running" >&2
    sleep 3
    continue
  fi
  if pgrep -af 'vigi-encode-stereo|vigi-stereo-bridge|stereonet_model|mipi_cam' >/dev/null; then
    echo "another video owner has CSI — pose standby" >&2
    sleep 5
    continue
  fi
  "$BIN" "$@" &
  pid=$!
  wait "${pid}"
  pid=""
  echo "pose encoder exited, retry in 3s" >&2
  sleep 3
done
