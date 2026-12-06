#!/usr/bin/env bash
# Detect which MIPI camera is present on RDK X5 and write /run/vigi-camera.env
# so boot/encode scripts pick the right open mode + quality profile.
#
#   mono   = IMX219 (or similar single CSI) → high-quality x264 source 0
#   stereo = 2× SC230AI module → SC230 open + stereo stack available
set -u

OUT="${VIGI_CAMERA_ENV:-/run/vigi-camera.env}"
KIND=unknown
SENSOR=unknown
HOST=-1
PIPE=0
RAW_W=640
RAW_H=480
CAM_FPS=15
ENC_W=640
ENC_H=480
ENC_FPS=8
ENC_BR=300000
X264_PRESET=ultrafast
STACK=mono   # mono | stereo

log() { echo "vigi-detect-camera: $*" >&2; }

# --- helpers ---------------------------------------------------------------
# True if an I2C client is bound at bus/addr (e.g. 4-0010), or i2cdetect
# shows a real device cell (UU / hex) — never match the row label "30:".
i2c_has() {
  local bus="$1" addr="$2" cell det
  addr="$(echo "${addr#0x}" | tr -d ':' | tr 'A-F' 'a-f')"
  [[ "$addr" =~ ^[0-9a-f][0-9a-f]$ ]] || return 1
  cell="$(printf '%d-%04x' "$bus" "0x$addr")"
  if [[ -e "/sys/bus/i2c/devices/$cell" ]]; then
    return 0
  fi
  command -v i2cdetect >/dev/null 2>&1 || return 1
  # Strip row labels (NN:) so "30:" never looks like device 0x30.
  det="$(i2cdetect -y "$bus" 2>/dev/null | sed -E 's/^[0-9a-fA-F]{2}://' | tr 'A-F' 'a-f' || true)"
  [[ -n "$det" ]] || return 1
  echo "$det" | grep -qE "(^|[[:space:]])${addr}([[:space:]]|$)"
}

sysfs_sensor_names() {
  local d name
  for d in /sys/bus/i2c/devices/*/name; do
    [[ -f "$d" ]] || continue
    name="$(tr 'A-Z' 'a-z' <"$d" 2>/dev/null || true)"
    [[ -n "$name" ]] && echo "$name"
  done
  for d in /sys/class/video4linux/video*/name; do
    [[ -f "$d" ]] || continue
    name="$(tr 'A-Z' 'a-z' <"$d" 2>/dev/null || true)"
    [[ -n "$name" ]] && echo "$name"
  done
}

# Kernel VIN attach is the strongest live signal (works even when i2c is busy).
vin_hint() {
  local msg
  msg="$(dmesg 2>/dev/null | grep -iE 'vin sensor|sensor_attach|imx219|sc230' | tail -80 || true)"
  if echo "$msg" | grep -qiE 'sensor_attach.*imx219|imx219 open|sensor_name = imx219'; then
    echo imx219
  elif echo "$msg" | grep -qiE 'sensor_attach.*sc230|sc230.*open|sensor_name = sc230'; then
    echo sc230ai
  fi
}

# --- probe -----------------------------------------------------------------
NAMES="$(sysfs_sensor_names | tr '\n' ' ')"
log "sysfs names: ${NAMES:-none}"
VIN="$(vin_hint || true)"
[[ -n "$VIN" ]] && log "vin hint: $VIN"

# Bound i2c clients first (authoritative on RDK: IMX219 = *-0010, SC230 = *-0030).
HAS_IMX=0
HAS_SC230=0
for d in /sys/bus/i2c/devices/*-0010; do
  [[ -e "$d" ]] || continue
  name="$(tr 'A-Z' 'a-z' <"$d/name" 2>/dev/null || true)"
  if [[ "$name" == *imx219* || -z "$name" ]]; then HAS_IMX=1; fi
done
for d in /sys/bus/i2c/devices/*-0030; do
  [[ -e "$d" ]] || continue
  name="$(tr 'A-Z' 'a-z' <"$d/name" 2>/dev/null || true)"
  if [[ "$name" == *sc230* || "$name" == *sc132* || -z "$name" ]]; then HAS_SC230=1; fi
done

if [[ "$HAS_IMX" -eq 1 && "$HAS_SC230" -eq 0 ]]; then
  KIND=mono
  SENSOR=imx219
  log "i2c client *-0010 present (IMX219)"
elif [[ "$HAS_SC230" -eq 1 && "$HAS_IMX" -eq 0 ]]; then
  KIND=stereo
  SENSOR=sc230ai
  log "i2c client *-0030 present (SC230AI)"
elif [[ "$HAS_IMX" -eq 1 && "$HAS_SC230" -eq 1 ]]; then
  # Both bound (rare) — trust VIN / last attach.
  if [[ "$VIN" == "sc230ai" ]]; then
    KIND=stereo; SENSOR=sc230ai
  else
    KIND=mono; SENSOR=imx219
  fi
  log "both i2c clients present — using kind=$KIND (vin=$VIN)"
fi

if [[ "$KIND" == "unknown" && -n "$VIN" ]]; then
  if [[ "$VIN" == "imx219" ]]; then
    KIND=mono; SENSOR=imx219
  else
    KIND=stereo; SENSOR=sc230ai
  fi
fi

if [[ "$KIND" == "unknown" ]]; then
  if echo "$NAMES" | grep -qE 'imx219'; then
    KIND=mono; SENSOR=imx219
  elif echo "$NAMES" | grep -qE 'sc230|sc132'; then
    KIND=stereo; SENSOR=sc230ai
  elif echo "$NAMES" | grep -qE 'imx477|imx708|ov5647|ov9281'; then
    KIND=mono
    SENSOR="$(echo "$NAMES" | tr ' ' '\n' | grep -E 'imx|ov' | head -1)"
  fi
fi

# I2C scan fallback (fixed: never match row labels like "30:").
if [[ "$KIND" == "unknown" ]]; then
  for bus in 0 1 2 3 4 5 6; do
    if i2c_has "$bus" 10; then
      KIND=mono
      SENSOR=imx219
      log "i2c bus $bus: found 0x10 (IMX219)"
      break
    fi
  done
fi
if [[ "$KIND" == "unknown" ]]; then
  for bus in 0 1 2 3 4 5 6; do
    if i2c_has "$bus" 30; then
      KIND=stereo
      SENSOR=sc230ai
      log "i2c bus $bus: found 0x30 (SC230AI)"
      break
    fi
  done
fi

# Last successful open hint (written by encoders) — ignore stale stereo if IMX bound.
if [[ "$KIND" == "unknown" && -f /run/vigi-camera.last ]]; then
  # shellcheck disable=SC1091
  source /run/vigi-camera.last
  KIND="${VIGI_CAM_KIND:-unknown}"
  SENSOR="${VIGI_CAM_SENSOR:-unknown}"
  log "reusing last detection: kind=$KIND sensor=$SENSOR"
fi

# Default to mono if still unknown — safer for the "normal camera" robot.
if [[ "$KIND" == "unknown" ]]; then
  KIND=mono
  SENSOR=imx219
  log "no sensor found — defaulting to mono/IMX219"
fi

# --- profiles --------------------------------------------------------------
case "$KIND" in
  stereo)
    STACK=stereo
    HOST=-1
    PIPE=0
    RAW_W=1920
    RAW_H=1080
    CAM_FPS=30
    # Stereo VPS to 720p is flaky on some boards; keep 640 for disparity eye,
    # but raise bitrate/fps vs the old ultra-capped stream.
    ENC_W="${VIGI_STEREO_ENCODE_W:-640}"
    ENC_H="${VIGI_STEREO_ENCODE_H:-480}"
    ENC_FPS="${VIGI_STEREO_ENCODE_FPS:-15}"
    ENC_BR="${VIGI_STEREO_ENCODE_BR:-1500000}"
    X264_PRESET=veryfast
    ;;
  mono|*)
    STACK=mono
    HOST=-1
    PIPE=0
    # RDK IMX219 reliably opens as 1920x1080@30; VPS downscales to encode size.
    # (A forced 1280x720 sensor mode fails chip-id probes on many boards.)
    RAW_W="${VIGI_MONO_RAW_W:-1920}"
    RAW_H="${VIGI_MONO_RAW_H:-1080}"
    CAM_FPS="${VIGI_MONO_CAM_FPS:-30}"
    # Default conservative for phone-hotspot uplinks; raise via VIGI_MONO_* if needed.
    ENC_W="${VIGI_MONO_ENCODE_W:-640}"
    ENC_H="${VIGI_MONO_ENCODE_H:-480}"
    ENC_FPS="${VIGI_MONO_ENCODE_FPS:-8}"
    ENC_BR="${VIGI_MONO_ENCODE_BR:-300000}"
    X264_PRESET="${VIGI_MONO_X264_PRESET:-ultrafast}"
    ;;
esac

# Optional overrides from environment always win.
HOST="${VIGI_CAM_INDEX:-$HOST}"
PIPE="${VIGI_CAM_PIPE:-$PIPE}"

umask 022
cat >"$OUT" <<EOF
# Generated by vigi-detect-camera.sh — $(date -Is 2>/dev/null || date)
VIGI_CAM_KIND=$KIND
VIGI_CAM_SENSOR=$SENSOR
VIGI_CAM_STACK=$STACK
VIGI_CAM_PIPE=$PIPE
VIGI_CAM_INDEX=$HOST
VIGI_CAM_RAW_W=$RAW_W
VIGI_CAM_RAW_H=$RAW_H
VIGI_CAM_FPS=$CAM_FPS
VIGI_ENCODE_W=$ENC_W
VIGI_ENCODE_H=$ENC_H
VIGI_ENCODE_FPS=$ENC_FPS
VIGI_ENCODE_BR=$ENC_BR
VIGI_X264_PRESET=$X264_PRESET
EOF
cp -f "$OUT" /run/vigi-camera.last 2>/dev/null || true
log "kind=$KIND sensor=$SENSOR stack=$STACK raw=${RAW_W}x${RAW_H}@${CAM_FPS} encode=${ENC_W}x${ENC_H}@${ENC_FPS} br=$ENC_BR preset=$X264_PRESET -> $OUT"
echo "$OUT"
