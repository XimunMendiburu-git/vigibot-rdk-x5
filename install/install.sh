#!/usr/bin/env bash
# Deploy vigibot-rdk-x5 files to /usr/local/vigiclient on RDK X5.
# Run as root on the board from a cloned repo, or via: ssh board 'sudo bash -s' < install/install.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="/usr/local/vigiclient"
BACKUP=""
FORCE_CONFIG=0

usage() {
  echo "Usage: sudo $0 [--force-config]"
  echo "  --force-config  overwrite ${TARGET}/robot.json (default: preserve existing)"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --force-config) FORCE_CONFIG=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1"; usage; exit 2 ;;
  esac
done

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run as root (sudo)."
  exit 1
fi

if [[ "$(uname -m)" != "aarch64" ]]; then
  echo "WARN: expected aarch64 RDK board, got $(uname -m)"
fi

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Missing required command: $1"
    exit 1
  fi
}

require_cmd node
require_cmd python3
require_cmd ffmpeg
require_cmd gcc
require_cmd git

if [[ ! -f /opt/hobot/model/x5/basic/yolov5s_v7_640x640_nv12.bin ]]; then
  echo "WARN: YOLO model not found at /opt/hobot/model/x5/basic/yolov5s_v7_640x640_nv12.bin"
fi

python3 -c "import Hobot.GPIO" 2>/dev/null || {
  echo "Missing Hobot.GPIO Python module"
  exit 1
}

if [[ ! -f "${TARGET}/clientrobotpi.js" ]]; then
  echo "ERROR: ${TARGET}/clientrobotpi.js not found."
  echo "Install the Vigibot client first, or run scripts/fetch-from-board.sh on your PC"
  echo "and redeploy including clientrobotpi.js."
  exit 1
fi

if [[ -d "${TARGET}" ]]; then
  BACKUP="${TARGET}.bak.$(date +%s)"
  echo "==> Backup ${TARGET} → ${BACKUP}"
  cp -a "${TARGET}" "${BACKUP}"
fi

mkdir -p "${TARGET}"

echo "==> Copy vigiclient/* → ${TARGET}/"
shopt -s nullglob
for f in "${REPO_ROOT}/vigiclient/"*; do
  base="$(basename "$f")"
  [[ "$base" == "README.md" ]] && continue
  if [[ -f "$f" ]]; then
    cp -a "$f" "${TARGET}/${base}"
  fi
done

chmod +x "${TARGET}/"*.sh 2>/dev/null || true
chmod +x "${TARGET}/"*.py 2>/dev/null || true
chmod +x "${REPO_ROOT}/install/"*.sh "${REPO_ROOT}/scripts/"*.sh 2>/dev/null || true

echo "==> Install WiringPi and build native GPIO helper"
bash "${REPO_ROOT}/install/install-wiringpi.sh"
bash "${REPO_ROOT}/scripts/build-gpio-helper.sh" "${TARGET}/rdk-gpio-helper"

echo "==> Install config examples (if missing)"
if [[ ! -f "${TARGET}/sys.json" ]]; then
  cp "${REPO_ROOT}/config/sys.json.example" "${TARGET}/sys.json"
  echo "    created ${TARGET}/sys.json from example"
else
  echo "    kept existing ${TARGET}/sys.json"
  python3 - <<'PY'
import json
from pathlib import Path
path = Path("/usr/local/vigiclient/sys.json")
data = json.loads(path.read_text())
def with_rotate(script):
    return [
        script,
        "WIDTH ",
        "HEIGHT ",
        "FPS ",
        "BITRATE ",
        "ROTATE",
    ]

# Keep all CMDDIFFUSION entries forwarding Vigibot CAMERAS[].ROTATE
# (v4l2-ctl is /usr/bin/true on RDK — software rotate in the encoders).
wanted_all = [
    with_rotate("/usr/local/vigiclient/vigi-encode-rdk.sh "),
    with_rotate("/usr/local/vigiclient/vigi-encode-yolo.sh "),
    with_rotate("/usr/local/vigiclient/vigi-encode-pose.sh "),
    with_rotate("/usr/local/vigiclient/vigi-encode-stereo.sh "),
]
cmds = data.setdefault("CMDDIFFUSION", [])
changed = False
while len(cmds) < len(wanted_all):
    cmds.append(wanted_all[len(cmds)])
    changed = True
for i, wanted in enumerate(wanted_all):
    if cmds[i] != wanted:
        cmds[i] = wanted
        changed = True
if changed:
    path.write_text(json.dumps(data, indent=1) + "\n")
    print("    updated CMDDIFFUSION entries (+ROTATE)")
else:
    print("    CMDDIFFUSION entries already include ROTATE")
PY
fi

if [[ ! -f "${TARGET}/robot.json" ]] || [[ "${FORCE_CONFIG}" -eq 1 ]]; then
  if [[ "${FORCE_CONFIG}" -eq 1 && -f "${TARGET}/robot.json" ]]; then
    cp "${TARGET}/robot.json" "${TARGET}/robot.json.bak.$(date +%s)"
  fi
  cp "${REPO_ROOT}/config/robot.json.example" "${TARGET}/robot.json"
  echo "    installed robot.json from example — EDIT NAME/PASSWORD before production"
else
  echo "    kept existing ${TARGET}/robot.json"
fi

echo "==> Python syntax check"
python3 -m py_compile "${TARGET}/rdk-gpio-helper.py"

echo "==> Build C++ video encoders (x264 / yolo / pose) if toolchain present"
INC_SP="${SPDEV_INC:-/home/sunrise/x5-hobot-spdev/src/clang}"
if command -v g++ >/dev/null && [[ -d "$INC_SP" ]]; then
  g++ -O2 -std=c++17 \
    "${TARGET}/vigi-encode-x264.cpp" \
    -o "${TARGET}/vigi-encode-x264" \
    -I"$INC_SP" -I"${TARGET}" -lx264 -lspcdev -lpthread \
    && chmod +x "${TARGET}/vigi-encode-x264" \
    && echo "    built vigi-encode-x264"

  g++ -O2 -std=c++17 \
    "${TARGET}/vigi-encode-yolo.cpp" \
    "${TARGET}/yolov5_post_process.cpp" \
    -o "${TARGET}/vigi-encode-yolo" \
    -I"$INC_SP" -I"${TARGET}" -lx264 -lspcdev -ldnn -lopencv_world -lpthread \
    && chmod +x "${TARGET}/vigi-encode-yolo" \
    && echo "    built vigi-encode-yolo"

  g++ -O2 -std=c++17 \
    "${TARGET}/vigi-encode-pose.cpp" \
    "${TARGET}/pose_post_process.cpp" \
    -o "${TARGET}/vigi-encode-pose" \
    -I"$INC_SP" -I"${TARGET}" -lx264 -lspcdev -ldnn -lopencv_world -lpthread \
    && chmod +x "${TARGET}/vigi-encode-pose" \
    && echo "    built vigi-encode-pose"

  if [[ -f /opt/ros/humble/setup.bash ]]; then
    # shellcheck disable=SC1091
    source /opt/ros/humble/setup.bash
  fi
  if [[ -f /opt/tros/humble/setup.bash ]]; then
    # shellcheck disable=SC1091
    source /opt/tros/humble/setup.bash
  fi
  export CMAKE_PREFIX_PATH="/opt/ros/humble:/opt/tros/humble${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
  if [[ -f /opt/ros/humble/share/rclcpp/cmake/rclcppConfig.cmake ]]; then
    mkdir -p /tmp/vigi-stereo-src
    cp "${TARGET}/vigi-encode-stereo.cpp" "${TARGET}/vigi_tap.h" /tmp/vigi-stereo-src/
    if [[ -f "${REPO_ROOT}/vigiclient/CMakeLists-stereo.txt" ]]; then
      cp "${REPO_ROOT}/vigiclient/CMakeLists-stereo.txt" /tmp/vigi-stereo-src/CMakeLists.txt
    fi
    rm -rf /tmp/vigi-stereo-build
    cmake -S /tmp/vigi-stereo-src -B /tmp/vigi-stereo-build -DCMAKE_BUILD_TYPE=Release \
      && cmake --build /tmp/vigi-stereo-build -j2 \
      && cp /tmp/vigi-stereo-build/vigi-encode-stereo "${TARGET}/vigi-encode-stereo" \
      && chmod +x "${TARGET}/vigi-encode-stereo" \
      && echo "    built vigi-encode-stereo"
  else
    echo "    WARN: rclcpp cmake missing — skip vigi-encode-stereo"
  fi
else
  echo "    WARN: g++ or SP headers missing — deploy prebuilt binaries or run rebuild-*-on-board.sh"
fi

echo "==> Install local AP portal"
mkdir -p "${TARGET}/local-ap/static"
if [[ -d "${REPO_ROOT}/local-ap" ]]; then
  # Preserve an existing ap.env (SSID / passwords set from the portal).
  KEEP_AP_ENV=""
  if [[ -f "${TARGET}/local-ap/ap.env" ]]; then
    KEEP_AP_ENV="$(mktemp)"
    cp "${TARGET}/local-ap/ap.env" "${KEEP_AP_ENV}"
  fi
  cp -a "${REPO_ROOT}/local-ap/." "${TARGET}/local-ap/"
  chmod +x "${TARGET}/local-ap/"*.sh "${TARGET}/local-ap/"*.py 2>/dev/null || true
  if [[ -n "${KEEP_AP_ENV}" ]]; then
    cp "${KEEP_AP_ENV}" "${TARGET}/local-ap/ap.env"
    rm -f "${KEEP_AP_ENV}"
  elif [[ ! -f "${TARGET}/local-ap/ap.env" && -f "${TARGET}/local-ap/ap.env.example" ]]; then
    cp "${TARGET}/local-ap/ap.env.example" "${TARGET}/local-ap/ap.env"
    chmod 600 "${TARGET}/local-ap/ap.env"
  fi
fi

echo "==> Install systemd units"
cp "${REPO_ROOT}/systemd/vigiclient.service" /etc/systemd/system/vigiclient.service
mkdir -p /etc/systemd/system/vigiclient.service.d
if [[ -f "${REPO_ROOT}/systemd/vigiclient.service.d/encode.conf" ]]; then
  cp "${REPO_ROOT}/systemd/vigiclient.service.d/encode.conf" \
    /etc/systemd/system/vigiclient.service.d/encode.conf
fi
if [[ -f "${REPO_ROOT}/systemd/vigi-ap.service" ]]; then
  cp "${REPO_ROOT}/systemd/vigi-ap.service" /etc/systemd/system/vigi-ap.service
  cp "${REPO_ROOT}/systemd/vigi-portal.service" /etc/systemd/system/vigi-portal.service
  systemctl enable vigi-ap.service vigi-portal.service >/dev/null
fi
if [[ -f "${REPO_ROOT}/local-ap/nm-unmanaged.conf" ]]; then
  mkdir -p /etc/NetworkManager/conf.d
  cp "${REPO_ROOT}/local-ap/nm-unmanaged.conf" /etc/NetworkManager/conf.d/99-vigi-ap.conf
  nmcli general reload 2>/dev/null || true
fi
systemctl daemon-reload

echo "==> Start local AP + portal (independent of vigiclient)"
systemctl start vigi-portal || echo "    WARN: vigi-portal failed to start"
if [[ -d /sys/class/net/wlan1 ]] || compgen -G "/sys/class/net/wlx*" >/dev/null; then
  systemctl start vigi-ap || echo "    WARN: vigi-ap failed (check hostapd / driver)"
else
  echo "    No USB Wi-Fi interface yet. On the board run:"
  echo "      sudo ${TARGET}/local-ap/install-rtl8811au.sh"
  echo "      sudo systemctl start vigi-ap"
fi

echo "==> Enable and restart vigiclient (optional cloud link)"
systemctl enable vigiclient
systemctl restart vigiclient || echo "    WARN: vigiclient failed — AP/portal stay up"
sleep 3

if [[ -x "${REPO_ROOT}/scripts/health-check.sh" ]]; then
  bash "${REPO_ROOT}/scripts/health-check.sh" || true
fi

echo ""
echo "Install complete."
echo "  Edit ${TARGET}/robot.json if using example credentials."
echo "  Logs: tail -f /var/log/vigiclient.log"
echo "  Local AP: SSID Robot-X5  password robotx5ap  http://10.42.0.1/"
echo "  Runbook: ${REPO_ROOT}/docs/known-issues.md"
