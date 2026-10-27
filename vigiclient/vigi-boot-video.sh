#!/usr/bin/env bash
# Start the Vigibot camera encoder as soon as :8043 is up.
# Hotspot only TAP-copies this stream (no second CSI encoder).
set -u
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}
export VIGI_PORT="${VIGI_PORT:-8043}"
export VIGI_TAP_PORT="${VIGI_TAP_PORT:-8050}"
export VIGI_HW_ENCODE=0

for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  if ss -ltn 2>/dev/null | grep -q ':8043'; then
    break
  fi
  sleep 1
done

# Default Hardware source 2 (pose). If another source is already live, exit.
if pgrep -a vigi-encode | grep -q '/usr/local/vigiclient/vigi-encode-'; then
  exit 0
fi
if pgrep -af 'vigi-stereo-bridge|stereonet_model|mipi_cam_dual' >/dev/null; then
  exit 0
fi

# ROTATE comes from Vigibot CAMERAS[].ROTATE once the cloud config arrives.
# Until then, honor VIGI_ROTATE (default 180 — common upside-down mount).
ROTATE="${VIGI_ROTATE:-180}"
exec /usr/local/vigiclient/vigi-encode-pose.sh 640 480 15 1500000 "$ROTATE"
