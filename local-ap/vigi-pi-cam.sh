#!/usr/bin/env bash
# Raspberry Pi CSI → stdout (vigiclient | nc :8043) + copy to portal TAP :8050.
# Drop-in replacement for processdiffusion (= /bin/cat on this image).
#
# Important: kill the whole process group on exit so tee/nc children do not
# become PID-1 zombies and block /dev/video0 on the next Diffusion start.
#
# TAP must never take down the cloud path: if :8050 is late/restarting, keep
# feeding stdout (nc → :8043) and retry the TAP in the background.
set -uo pipefail
DEV="${1:-/dev/video0}"
TAP_PORT="${VIGI_TAP_PORT:-8050}"

if [[ ! -e "$DEV" ]]; then
  echo "vigi-pi-cam: missing $DEV" >&2
  exit 1
fi

# New process group so vigiclient SIGTERM (or our trap) reaps tee/nc too.
pgid_setup() {
  if command -v setsid >/dev/null 2>&1 && [[ -z "${VIGI_PI_CAM_SETSID:-}" ]]; then
    export VIGI_PI_CAM_SETSID=1
    exec setsid "$0" "$@"
  fi
}
pgid_setup "$@"

cleanup() {
  # Kill children of this script (tee, nc, ffmpeg) — not unrelated processes.
  pkill -P $$ 2>/dev/null || true
  # Also kill anything still in our session/process group.
  kill -- -$$ 2>/dev/null || true
}
trap cleanup EXIT TERM INT

tap_copy() {
  # Resilient TAP: reconnect forever; never exit the writer side of tee.
  while true; do
    nc -q 0 127.0.0.1 "${TAP_PORT}" 2>/dev/null || \
      nc -w 3600 127.0.0.1 "${TAP_PORT}" 2>/dev/null || true
    sleep 1
  done
}

if command -v ffmpeg >/dev/null 2>&1; then
  # stdout → parent (nc :8043). TAP is best-effort via process substitution;
  # ignore SIGPIPE from a dead TAP so pipefail does not kill cloud video.
  set +o pipefail
  ffmpeg -hide_banner -loglevel error \
    -f v4l2 -input_format h264 \
    -video_size "${VIGI_PI_CAM_W:-640}x${VIGI_PI_CAM_H:-480}" \
    -framerate "${VIGI_PI_CAM_FPS:-15}" \
    -i "$DEV" -c:v copy -f h264 pipe:1 \
    | tee >(tap_copy >/dev/null)
else
  set +o pipefail
  cat "$DEV" | tee >(tap_copy >/dev/null)
fi
