#!/usr/bin/env bash
# Video source 2 — body-pose overlay (full C++).
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}

<<<<<<< Updated upstream
# Give a dying previous CSI session time to release before we open.
sleep 1
=======
# Inherit mono/stereo MIPI profile for vigi_camera.h open order.
if [[ -f /run/vigi-camera.env ]]; then
  # shellcheck disable=SC1091
  set -a
  source /run/vigi-camera.env
  set +a
elif [[ -x /usr/local/vigiclient/vigi-detect-camera.sh ]]; then
  /usr/local/vigiclient/vigi-detect-camera.sh >/dev/null || true
  if [[ -f /run/vigi-camera.env ]]; then
    set -a
    # shellcheck disable=SC1091
    source /run/vigi-camera.env
    set +a
  fi
fi
>>>>>>> Stashed changes

BIN=/usr/local/vigiclient/vigi-encode-pose
if [[ ! -x "$BIN" ]]; then
  echo "missing $BIN — build with rebuild-pose-cpp-on-board.sh" >&2
  exit 1
fi
exec "$BIN" "$@"
